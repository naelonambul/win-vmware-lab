# Runbook: Apache Spark 3.5 Standalone Cluster

> Ubuntu 24.04 + OpenJDK 11 + Apache Spark `3.5.10` 기준 2노드 Standalone 클러스터 런북. `spark-class` 포그라운드 실행을 systemd로 관리하여 재부팅 자동 복구와 멱등성을 보장한다.

---

## 1. 대상 버전 및 출처 (Sources)
- **시스템 / 버전**: Apache Spark `3.5.10` (`spark-3.5.10-bin-hadoop3.tgz`) + OpenJDK 11 (`openjdk-11-jdk-headless`)
- **게스트 OS**: `ubuntu-24.04`
- **공식 문서 링크**:
  - Spark Standalone Mode: https://spark.apache.org/docs/3.5.10/spark-standalone.html
  - Submitting Applications: https://spark.apache.org/docs/3.5.10/submitting-applications.html
- **조사 일자**: `2026-11-27`

---

## 2. 멀티 호스트 토폴로지 & Bridged LAN IP 계획

| 호스트(노트북) | VM 이름 | 역할(Group) | Bridged 고정 IP | 주요 포트 | 비고 |
|---|---|---|---|---|---|
| `playdata` (또는 호스트 A) | `spark-master` | `spark_master` | `192.168.0.223/24` | `22, 7077, 8080` | Spark Master + Web UI |
| `playdata` (또는 호스트 B) | `spark-worker` | `spark_worker` | `192.168.0.224/24` | `22, 8081` | Spark Worker (2 cores / 2g) |

- **공통 게이트웨이 / DNS**: `192.168.0.1` / `1.1.1.1`
- **리소스 권장**: Master 2 vCPU / 2048 MB RAM, Worker 2 vCPU / 3072 MB RAM

---

## 3. 설정 선행 vs 기동 선행 원칙
- **설정 선행**: `/etc/hosts` 등록 → OpenJDK 11 및 Spark 3.5.10 배치 → `spark-env.sh` 작성 → `spark-master` / `spark-worker` systemd 유닛 등록 및 기동.
- **멱등성**: `unarchive`는 `creates`로 가드하고, `spark-env.sh` 및 systemd 유닛은 변경 시에만 적용한다.

---

## 4. 초기 기동 및 부트스트랩 순서 (Initial Boot Order)

1. **오프라인 준비**: `.\lab.cmd up` (`spark-master`, `spark-worker` OFF 생성)
2. **Step 1 — Master 기동**: `.\lab.cmd up spark-master` → `.\lab.cmd check --peer 192.168.0.223:22 --wait 90`
3. **Step 2 — Worker 기동**: `.\lab.cmd up spark-worker` → `.\lab.cmd check --peer 192.168.0.224:22 --wait 90`
4. **Step 3 — Ansible 구성 및 멱등성 확인**: `.\lab.cmd configure ansible/spark/site.yml` (2회 재실행 `changed=0` 확인)

---

## 5. 정상 종료 순서 (Full Shutdown Order)

1. **Worker 먼저 종료**: `sudo systemctl stop spark-worker` → `.\lab.cmd down spark-worker`
2. **Master 나중 종료**: `sudo systemctl stop spark-master` → `.\lab.cmd down spark-master`

---

## 6. 전체 재기동 순서 (Restart Order)

1. **Master 먼저 기동**: `.\lab.cmd up spark-master` → `.\lab.cmd check --peer 192.168.0.223:7077 --wait 90` → `.\lab.cmd check --peer 192.168.0.223:8080 --wait 90`
2. **Worker 나중 기동**: `.\lab.cmd up spark-worker` → `.\lab.cmd check --peer 192.168.0.224:8081 --wait 90`
3. **복구 확인**: `http://192.168.0.223:8080/json/`의 `aliveworkers == 1` 확인 및 `spark-submit --master spark://spark-master:7077` 재실행.

---

## 7. 검증 명령 & 알려진 함정 (Verification & Pitfalls)
- **검증 명령**:
  - `curl -s http://192.168.0.223:8080/json/` (`aliveworkers: 1`, `completedapps` 증가 확인)
  - `sudo -u spark /opt/spark/bin/spark-submit --class org.apache.spark.examples.SparkPi --master spark://spark-master:7077 --executor-memory 1g --total-executor-cores 2 /opt/spark/examples/jars/spark-examples_2.12-3.5.10.jar 20`
- **알려진 함정**:
  - `--master local[*]`로 실행하면 Worker를 전혀 쓰지 않으므로 반드시 `--master spark://spark-master:7077`과 Master JSON API의 `completedapps` 증가로 실제 분산 실행을 검증해야 한다.
