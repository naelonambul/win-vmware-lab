# Runbook: Apache Hadoop 3.4 (HDFS + YARN)

> Ubuntu 24.04 + OpenJDK 11 + Apache Hadoop `3.4.1` (`lean` 배포판) 기준 2노드 HDFS/YARN 클러스터 런북. systemd 유닛으로 각 데몬을 직접 관리하여 SSH 데몬 스크립트 의존성 없이 재부팅 복구와 멱등성을 보장한다.

---

## 1. 대상 버전 및 출처 (Sources)
- **시스템 / 버전**: Apache Hadoop `3.4.1` (`hadoop-3.4.1-lean.tar.gz`) + OpenJDK 11 (`openjdk-11-jdk-headless`)
- **게스트 OS**: `ubuntu-24.04`
- **공식 문서 링크**:
  - Hadoop 3.4.1 Cluster Setup: https://hadoop.apache.org/docs/r3.4.1/hadoop-project-dist/hadoop-common/ClusterSetup.html
  - HDFS Commands Guide: https://hadoop.apache.org/docs/r3.4.1/hadoop-project-dist/hadoop-hdfs/HDFSCommands.html
  - YARN Commands: https://hadoop.apache.org/docs/r3.4.1/hadoop-yarn/hadoop-yarn-site/YarnCommands.html
- **조사 일자**: `2026-11-27`

---

## 2. 멀티 호스트 토폴로지 & Bridged LAN IP 계획

| 호스트(노트북) | VM 이름 | 역할(Group) | Bridged 고정 IP | 주요 포트 | 비고 |
|---|---|---|---|---|---|
| `playdata` (또는 호스트 A) | `hadoop-master` | `hadoop_master` | `192.168.0.221/24` | `22, 9000, 9870, 8032, 8088` | NameNode + ResourceManager |
| `playdata` (또는 호스트 B) | `hadoop-worker` | `hadoop_worker` | `192.168.0.222/24` | `22, 9864, 9866, 8042` | DataNode + NodeManager |

- **공통 게이트웨이 / DNS**: `192.168.0.1` / `1.1.1.1`
- **리소스 권장**: 각 2 vCPU / 3072 MB RAM (`dfs.replication=1`, `yarn.nodemanager.resource.memory-mb=2048`)

---

## 3. 설정 선행 vs 기동 선행 원칙
- **설정 선행**: `/etc/hosts` 등록 → OpenJDK 11 및 Hadoop 3.4.1 배치 → `core-site.xml`, `hdfs-site.xml`, `yarn-site.xml`, `mapred-site.xml`, `hadoop-env.sh` 작성 → systemd 유닛 등록.
- **비가역 초기화 / 중복 가드**: NameNode 포맷(`hdfs namenode -format -nonInteractive`)은 `/data/hdfs/namenode/current/VERSION` 부재 시 1회만 실행하여 재실행 시 기존 블록 메타데이터 유실을 방지한다.

---

## 4. 초기 기동 및 부트스트랩 순서 (Initial Boot Order)

1. **오프라인 준비**: `.\lab.cmd up` (`hadoop-master`, `hadoop-worker` OFF 생성)
2. **Step 1 — Master 기동**: `.\lab.cmd up hadoop-master` → `.\lab.cmd check --peer 192.168.0.221:22 --wait 90`
3. **Step 2 — Worker 기동**: `.\lab.cmd up hadoop-worker` → `.\lab.cmd check --peer 192.168.0.222:22 --wait 90`
4. **Step 3 — Ansible 구성 및 멱등성 확인**: `.\lab.cmd configure ansible/hadoop/site.yml` (2회 재실행 `changed=0` 확인)

---

## 5. 정상 종료 순서 (Full Shutdown Order)

1. **Worker 먼저 종료**: `sudo systemctl stop hadoop-nodemanager hadoop-datanode` → `.\lab.cmd down hadoop-worker`
2. **Master 나중 종료**: `sudo systemctl stop hadoop-resourcemanager hadoop-namenode` → `.\lab.cmd down hadoop-master`

---

## 6. 전체 재기동 순서 (Restart Order)

1. **Master 먼저 기동**: `.\lab.cmd up hadoop-master` → `.\lab.cmd check --peer 192.168.0.221:9870 --wait 90` → `.\lab.cmd check --peer 192.168.0.221:8088 --wait 90`
2. **Worker 나중 기동**: `.\lab.cmd up hadoop-worker` → `.\lab.cmd check --peer 192.168.0.222:8042 --wait 90`
3. **복구 확인**: `hdfs dfsadmin -safemode get` (`OFF`), `hdfs dfsadmin -report` (`Live datanodes (1)`), `yarn node -list` (`Total Nodes:1`), 재기동 전/후 HDFS 파일 영속성 확인.

---

## 7. 검증 명령 & 알려진 함정 (Verification & Pitfalls)
- **검증 명령**:
  - `sudo -u hadoop /opt/hadoop/bin/hdfs dfsadmin -report`
  - `sudo -u hadoop /opt/hadoop/bin/yarn node -list`
  - `sudo -u hadoop /opt/hadoop/bin/hdfs dfs -mkdir -p /lab-test && echo before_restart | sudo -u hadoop /opt/hadoop/bin/hdfs dfs -put - /lab-test/m1.txt`
- **알려진 함정**:
  - NameNode를 이미 포맷된 상태에서 재포맷하면 `clusterID`가 바뀌어 DataNode가 등록을 거부한다. 반드시 `/data/hdfs/namenode/current/VERSION` 존재 여부로 가드해야 한다.
  - 컨테이너 가상 메모리 검사(`yarn.nodemanager.vmem-check-enabled`)는 소형 랩 VM에서 JDK 가상 메모리 예약 때문에 컨테이너를 오탐 종료시킬 수 있으므로 `false`로 설정한다.
