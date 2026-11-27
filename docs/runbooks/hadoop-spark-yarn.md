# Runbook: Hadoop 3.4 + Spark 3.5 (Spark on YARN)

> Apache Hadoop `3.4.1` (HDFS + YARN) 위에 Apache Spark `3.5.10`를 YARN 모드로 실행하는 통합 런북. YARN NodeManager 메모리를 AM + Executor + 오버헤드 기준으로 여유 있게 배치하여 소형 랩 VM에서도 안정적으로 분산 작업을 수행한다.

---

## 1. 대상 버전 및 출처 (Sources)
- **시스템 / 버전**: Apache Hadoop `3.4.1` (`lean`) + Apache Spark `3.5.10` (`bin-hadoop3`) + OpenJDK 11 (`openjdk-11-jdk-headless`)
- **게스트 OS**: `ubuntu-24.04`
- **공식 문서 링크**:
  - Running Spark on YARN: https://spark.apache.org/docs/3.5.10/running-on-yarn.html
  - Hadoop 3.4.1 Cluster Setup: https://hadoop.apache.org/docs/r3.4.1/hadoop-project-dist/hadoop-common/ClusterSetup.html
- **조사 일자**: `2026-11-27`

---

## 2. 멀티 호스트 토폴로지 & Bridged LAN IP 계획

| 호스트(노트북) | VM 이름 | 역할(Group) | Bridged 고정 IP | 주요 포트 | 비고 |
|---|---|---|---|---|---|
| `playdata` (또는 호스트 A) | `hadoop-master` | `hadoop_master` | `192.168.0.221/24` | `22, 9000, 9870, 8032, 8088` | NameNode + ResourceManager + Spark Client |
| `playdata` (또는 호스트 B) | `hadoop-worker` | `hadoop_worker` | `192.168.0.222/24` | `22, 9864, 9866, 8042` | DataNode + NodeManager (`3072 MB` YARN) |

- **공통 게이트웨이 / DNS**: `192.168.0.1` / `1.1.1.1`
- **리소스 권장**: Master 2 vCPU / 3072 MB RAM, Worker 2 vCPU / 4096 MB RAM (`yarn.nodemanager.resource.memory-mb=3072`)

---

## 3. 설정 선행 vs 기동 선행 원칙
- **설정 선행**: Hadoop 3.4.1(HDFS + YARN)을 먼저 구성·기동하고 DataNode/NodeManager 등록을 확인한 뒤, Master에 Spark 3.5.10를 배치하고 `HADOOP_CONF_DIR=/opt/hadoop/etc/hadoop`을 연결한다.
- **비가역 초기화 / 중복 가드**: NameNode 포맷은 `/data/hdfs/namenode/current/VERSION` 부재 시 1회만 수행한다.

---

## 4. 초기 기동 및 부트스트랩 순서 (Initial Boot Order)

1. **오프라인 준비**: `.\lab.cmd up`
2. **Step 1 — Master 기동**: `.\lab.cmd up hadoop-master` → `.\lab.cmd check --peer 192.168.0.221:22 --wait 90`
3. **Step 2 — Worker 기동**: `.\lab.cmd up hadoop-worker` → `.\lab.cmd check --peer 192.168.0.222:22 --wait 90`
4. **Step 3 — Ansible 구성 및 멱등성 확인**: `.\lab.cmd configure ansible/hadoop-spark/site.yml` (2회 재실행 `changed=0` 확인)

---

## 5. 정상 종료 순서 (Full Shutdown Order)

1. **Worker 먼저 종료**: `sudo systemctl stop hadoop-nodemanager hadoop-datanode` → `.\lab.cmd down hadoop-worker`
2. **Master 나중 종료**: `sudo systemctl stop hadoop-resourcemanager hadoop-namenode` → `.\lab.cmd down hadoop-master`

---

## 6. 전체 재기동 순서 (Restart Order)

1. **Master 먼저 기동**: `.\lab.cmd up hadoop-master` → `.\lab.cmd check --peer 192.168.0.221:9870 --wait 90` → `.\lab.cmd check --peer 192.168.0.221:8088 --wait 90`
2. **Worker 나중 기동**: `.\lab.cmd up hadoop-worker` → `.\lab.cmd check --peer 192.168.0.222:8042 --wait 90`
3. **복구 확인**: HDFS SafeMode `OFF` 확인 → 기존 HDFS 출력 유지 확인 → Spark-on-YARN 작업 재실행.

---

## 7. 검증 명령 & 알려진 함정 (Verification & Pitfalls)
- **검증 명령**:
  - `sudo -u hadoop env JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 HADOOP_CONF_DIR=/opt/hadoop/etc/hadoop /opt/spark/bin/spark-submit --master yarn --deploy-mode client --driver-memory 512m --executor-memory 768m --executor-cores 1 --num-executors 1 /opt/spark/lab_yarn_wc.py hdfs://hadoop-master:9000/yarn-spark-test/input.txt hdfs://hadoop-master:9000/yarn-spark-test/output1`
  - `sudo -u hadoop env JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 /opt/hadoop/bin/yarn application -list -appStates FINISHED`
- **알려진 함정**:
  - YARN NodeManager 메모리(`yarn.nodemanager.resource.memory-mb`)가 AM(512m + overhead 384m) + Executor(768m + overhead 384m) 합계보다 작으면 Spark 잡이 `ACCEPTED` 상태에서 영구 대기한다. Worker VM을 4096 MB RAM, NodeManager를 3072 MB로 설정하면 안정적으로 실행된다.
  - PySpark를 YARN에서 실행할 때 Worker와 Master 모두 `python3`가 설치되어 있어야 한다(Ubuntu 24.04 기본 포함).
