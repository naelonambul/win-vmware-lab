# Runbook: Apache Kafka 4.0 (KRaft Mode)

> Ubuntu 24.04 + OpenJDK 17 + Apache Kafka `4.1.2` (`kafka_2.13-4.1.2.tgz`) 기준 KRaft(ZooKeeper 미사용) 브로커/컨트롤러 + 별도 클라이언트 VM 간 Bridged LAN 검증 런북.

---

## 1. 대상 버전 및 출처 (Sources)
- **시스템 / 버전**: Apache Kafka `4.1.2` (KRaft) + OpenJDK 17 (`openjdk-17-jdk-headless`)
- **게스트 OS**: `ubuntu-24.04`
- **공식 문서 링크**:
  - Kafka 4.0 Quickstart: https://kafka.apache.org/40/documentation.html#quickstart
  - KRaft Mode Overview: https://kafka.apache.org/40/documentation.html#kraft
- **조사 일자**: `2026-11-27`

---

## 2. 멀티 호스트 토폴로지 & Bridged LAN IP 계획

| 호스트(노트북) | VM 이름 | 역할(Group) | Bridged 고정 IP | 주요 포트 | 비고 |
|---|---|---|---|---|---|
| `playdata` (또는 호스트 A) | `kafka-broker` | `kafka_broker` | `192.168.0.225/24` | `22, 9092, 9093` | Combined KRaft broker+controller |
| `playdata` (또는 호스트 B) | `kafka-client` | `kafka_client` | `192.168.0.226/24` | `22` | 원격 Producer/Consumer CLI 검증 |

- **공통 게이트웨이 / DNS**: `192.168.0.1` / `1.1.1.1`
- **리소스 권장**: Broker 2 vCPU / 3072 MB RAM, Client 2 vCPU / 2048 MB RAM

---

## 3. 설정 선행 vs 기동 선행 원칙
- **설정 선행**: OpenJDK 17 및 Kafka 4.1.2 배치 → `kraft-server.properties` 작성(`advertised.listeners=PLAINTEXT://<브로커IP>:9092`) → KRaft 스토리지 포맷 → `kafka` systemd 유닛 기동.
- **비가역 초기화 / 중복 가드**: `kafka-storage.sh format`은 `/data/kafka-logs/meta.properties` 부재 시 1회만 실행하여 기존 토픽 및 오프셋 데이터 유실을 방지한다.

---

## 4. 초기 기동 및 부트스트랩 순서 (Initial Boot Order)

1. **오프라인 준비**: `.\lab.cmd up`
2. **Step 1 — Broker 기동**: `.\lab.cmd up kafka-broker` → `.\lab.cmd check --peer 192.168.0.225:22 --wait 90`
3. **Step 2 — Client 기동**: `.\lab.cmd up kafka-client` → `.\lab.cmd check --peer 192.168.0.226:22 --wait 90`
4. **Step 3 — Ansible 구성 및 멱등성 확인**: `.\lab.cmd configure ansible/kafka/site.yml` (2회 재실행 `changed=0` 확인)

---

## 5. 정상 종료 순서 (Full Shutdown Order)

1. **Client 먼저 종료**: `.\lab.cmd down kafka-client`
2. **Broker 나중 종료**: `sudo systemctl stop kafka` → `.\lab.cmd down kafka-broker`

---

## 6. 전체 재기동 순서 (Restart Order)

1. **Broker 먼저 기동**: `.\lab.cmd up kafka-broker` → `.\lab.cmd check --peer 192.168.0.225:9092 --wait 90`
2. **Client 나중 기동**: `.\lab.cmd up kafka-client` → `.\lab.cmd check --peer 192.168.0.226:22 --wait 90`
3. **복구 확인**: Client에서 원격 `--bootstrap-server 192.168.0.225:9092`로 재기동 전 메시지 영속성 확인 및 신규 메시지 생산/소비 확인.

---

## 7. 검증 명령 & 알려진 함정 (Verification & Pitfalls)
- **검증 명령 (Client VM에서 실행)**:
  - `/opt/kafka/bin/kafka-topics.sh --bootstrap-server 192.168.0.225:9092 --create --if-not-exists --topic lab-events --partitions 1 --replication-factor 1`
  - `printf "before_restart\n" | /opt/kafka/bin/kafka-console-producer.sh --bootstrap-server 192.168.0.225:9092 --topic lab-events`
  - `/opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server 192.168.0.225:9092 --topic lab-events --from-beginning --max-messages 1 --timeout-ms 10000`
- **알려진 함정**:
  - Kafka 4.0은 Java 17 이상이 필수다(Java 11에서는 기동 실패).
  - `advertised.listeners`를 `localhost`로 두면 브로커 로컬에서는 되지만 다른 VM에서 메타데이터 응답을 받은 뒤 접속이 실패한다. 반드시 Bridged LAN IP를 지정해야 한다.
