# Runbook: Hadoop + Spark + Kafka (Structured Streaming on YARN + HDFS Checkpoint)

> Apache Hadoop `3.4.1` (HDFS + YARN) + Apache Spark `3.5.10` (`spark-sql-kafka-0-10_2.12:3.5.10`) + Apache Kafka `4.1.2` (KRaft) 통합 런북. Kafka 토픽 이벤트를 YARN 위 Spark Structured Streaming으로 소비해 HDFS에 저장하고, HDFS 체크포인트를 통해 전체 재기동 후에도 중복·유실 없이 이어서 처리(exactly-once offset resume)함을 검증한다.

---

## 1. 대상 버전 및 출처 (Sources)
- **시스템 / 버전**:
  - Apache Hadoop `3.4.1` (`lean`) + OpenJDK 11
  - Apache Spark `3.5.10` (`bin-hadoop3`) + `org.apache.spark:spark-sql-kafka-0-10_2.12:3.5.10`
  - Apache Kafka `4.1.2` (KRaft) + OpenJDK 17
- **게스트 OS**: `ubuntu-24.04`
- **공식 문서 링크**:
  - Structured Streaming + Kafka Integration Guide (3.5.10): https://spark.apache.org/docs/3.5.10/structured-streaming-kafka-integration.html
  - Running Spark on YARN: https://spark.apache.org/docs/3.5.10/running-on-yarn.html
  - Kafka 4.0 KRaft Quickstart: https://kafka.apache.org/40/documentation.html#quickstart
- **조사 일자**: `2026-11-27`

---

## 2. 멀티 호스트 토폴로지 & Bridged LAN IP 계획

| 호스트(노트북) | VM 이름 | 역할(Group) | Bridged 고정 IP | 주요 포트 | 비고 |
|---|---|---|---|---|---|
| `playdata` (또는 호스트 A) | `hsk-master` | `hsk_master` | `192.168.0.227/24` | `22, 9000, 9870, 8032, 8088, 9092, 9093` | NameNode + ResourceManager + Kafka KRaft + Spark Client |
| `playdata` (또는 호스트 B) | `hsk-worker` | `hsk_worker` | `192.168.0.228/24` | `22, 9864, 9866, 8042` | DataNode + NodeManager (`6144 MB` / `4 vcores`) |

- **공통 게이트웨이 / DNS**: `192.168.0.1` / `1.1.1.1`
- **리소스 권장**: Master 4 vCPU / 6144 MB RAM, Worker 4 vCPU / 8192 MB RAM

---

## 3. 설정 선행 vs 기동 선행 원칙
- **Java 분리**: Hadoop/Spark는 `JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64`, Kafka 4.0은 `JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64`로 systemd 유닛과 스크립트에서 명시 분리한다.
- **비가역 초기화 / 중복 가드**:
  - HDFS NameNode 포맷은 `/data/hdfs/namenode/current/VERSION` 부재 시 1회만 수행.
  - Kafka KRaft 스토리지 포맷은 `/data/kafka-logs/meta.properties` 부재 시 1회만 수행.

---

## 4. 초기 기동 및 부트스트랩 순서 (Initial Boot Order)

1. **오프라인 준비**: `.\lab.cmd up`
2. **Step 1 — Master 기동**: `.\lab.cmd up hsk-master` → `.\lab.cmd check --peer 192.168.0.227:22 --wait 90`
3. **Step 2 — Worker 기동**: `.\lab.cmd up hsk-worker` → `.\lab.cmd check --peer 192.168.0.228:22 --wait 90`
4. **Step 3 — Ansible 구성 및 멱등성 확인**: `.\lab.cmd configure ansible/hadoop-spark-kafka/site.yml` (2회 재실행 `changed=0` 확인)

---

## 5. 정상 종료 순서 (Full Shutdown Order)

1. **Worker 먼저 종료**: `sudo systemctl stop hadoop-nodemanager hadoop-datanode` → `.\lab.cmd down hsk-worker`
2. **Master 나중 종료**: `sudo systemctl stop kafka hadoop-resourcemanager hadoop-namenode` → `.\lab.cmd down hsk-master`

---

## 6. 전체 재기동 순서 (Restart Order)

1. **Master 먼저 기동**: `.\lab.cmd up hsk-master` → `.\lab.cmd check --peer 192.168.0.227:9870 --wait 90` → `.\lab.cmd check --peer 192.168.0.227:8088 --wait 90` → `.\lab.cmd check --peer 192.168.0.227:9092 --wait 90`
2. **Worker 나중 기동**: `.\lab.cmd up hsk-worker` → `.\lab.cmd check --peer 192.168.0.228:8042 --wait 90`
3. **복구 확인**: HDFS SafeMode `OFF` 확인 → Kafka에 추가 10건 생산 → 동일 Structured Streaming 잡 재실행 → HDFS 출력 총 20건(중복 0, 유실 0) 확인.

---

## 7. 검증 명령 & 알려진 함정 (Verification & Pitfalls)
- **검증 명령**:
  - Kafka 10건 생산 → `spark-submit --master yarn --deploy-mode client --packages org.apache.spark:spark-sql-kafka-0-10_2.12:3.5.10 /opt/spark/lab_kafka_to_hdfs.py` (`trigger(availableNow=True)`)
  - 재기동 후 10건 추가 생산 → 동일 `spark-submit` 재실행 → HDFS JSON 라인 수 = `20` 및 고유 이벤트 수 = `20` 확인.
- **알려진 함정**:
  - `spark-sql-kafka-0-10_2.12:3.5.10` 좌표는 Spark의 Scala 버전(`2.12`)과 정확히 일치해야 한다.
  - `spark.jars.ivy` 캐시 경로(`/var/lib/hadoop/.ivy2`)가 쓰기 가능해야 `--packages` 다운로드가 성공한다.
