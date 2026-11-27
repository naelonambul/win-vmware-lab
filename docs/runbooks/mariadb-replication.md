# Runbook: MariaDB Primary/Replica Replication (10.11 LTS)

> Ubuntu 24.04 기본 `mariadb-server`(10.11 LTS) 기준 GTID 비동기 Primary/Replica 복제 런북.

---

## 1. 대상 버전 및 출처 (Sources)
- **시스템 / 버전**: MariaDB `10.11` LTS (Ubuntu 24.04 `mariadb-server` 공식 패키지)
- **게스트 OS**: `ubuntu-24.04`
- **공식 문서 링크**:
  - Setting Up Replication: https://mariadb.com/kb/en/setting-up-replication/
  - Global Transaction ID (`MASTER_USE_GTID=slave_pos`): https://mariadb.com/kb/en/gtid/
  - `SHOW REPLICA STATUS`: https://mariadb.com/kb/en/show-replica-status/
- **운영 주의사항**:
  - Ubuntu 24.04 기본 `50-server.cnf`는 `bind-address = 127.0.0.1`이므로 별도 `60-replication.cnf`에서 `0.0.0.0`으로 열어야 타 VM에서 3306 접속 가능.
  - Replica에 `read_only = ON`을 설정해 일반 계정의 오기록을 방지(복제 스레드 및 `SUPER` 권한은 정상 기록).
- **조사 일자**: `2026-11-27`

---

## 2. 멀티 호스트 토폴로지 & Bridged LAN IP 계획

| 호스트(노트북) | VM 이름 | 역할(Group) | Bridged 고정 IP | 주요 포트 | 비고 |
|---|---|---|---|---|---|
| `playdata` (또는 호스트 A) | `mariadb-primary` | `mariadb_primary` | `192.168.0.215/24` | `22, 3306` | `server_id = 1`, `log_bin` |
| `playdata` (또는 호스트 B) | `mariadb-replica` | `mariadb_replica` | `192.168.0.216/24` | `22, 3306` | `server_id = 2`, `read_only = ON` |

- **공통 게이트웨이 / DNS**: `192.168.0.1` / `1.1.1.1`
- **리소스 권장**: 각 2 vCPU / 2048 MB RAM

---

## 3. 설정 선행 vs 기동 선행 원칙
- **패키지 설치 및 설정**: Ubuntu `mariadb-server` 설치 후 `/etc/mysql/mariadb.conf.d/60-replication.cnf`로 `server_id`, `log_bin`, `binlog_format = ROW`, `gtid_strict_mode = ON`, `bind-address = 0.0.0.0`(Replica는 `read_only = ON` 추가)을 배치하고 재시작.
- **비가역 초기화 / 중복 실행 가드**:
  - Replica는 `SHOW REPLICA STATUS`에서 `Slave_IO_Running=Yes` 및 `Slave_SQL_Running=Yes`가 이미 정상이면 `CHANGE MASTER TO` / `RESET REPLICA`를 다시 실행하지 않음(2회 실행 시 `changed=0` 멱등성 유지).

---

## 4. 초기 기동 및 부트스트랩 순서 (Initial Boot Order)

1. **오프라인 준비**: `.\lab.cmd up` (OFF 상태로 `mariadb-primary`, `mariadb-replica` 클론·부트스트랩)
2. **Step 1 — Primary 기동**:
   - `.\lab.cmd up mariadb-primary`
   - `.\lab.cmd check --peer 192.168.0.215:22 --wait 90`
   - `.\lab.cmd check mariadb-primary`
3. **Step 2 — Replica 기동**:
   - `.\lab.cmd up mariadb-replica`
   - `.\lab.cmd check --peer 192.168.0.216:22 --wait 90`
   - `.\lab.cmd check mariadb-replica`
4. **Step 3 — Ansible 구성 및 복제 검증**:
   - `.\lab.cmd configure ansible/mariadb/site.yml`
   - 2회 재실행(`.\lab.cmd configure ansible/mariadb/site.yml`)으로 멱등성(`changed=0 failed=0`) 확인
   - Primary에 마커 행 INSERT → Replica에서 SELECT 및 `SHOW REPLICA STATUS` 확인

---

## 5. 정상 종료 순서 (Full Shutdown Order)

1. **Replica 먼저 종료**: Replica에서 `sudo systemctl stop mariadb` → `.\lab.cmd down mariadb-replica`
2. **Primary 나중 종료**: Primary에서 `sudo systemctl stop mariadb` → `.\lab.cmd down mariadb-primary`

---

## 6. 전체 재기동 순서 (Restart Order)

1. **Primary 먼저 기동**: `.\lab.cmd up mariadb-primary` → `.\lab.cmd check --peer 192.168.0.215:3306 --wait 90`
2. **Replica 나중 기동**: `.\lab.cmd up mariadb-replica` → `.\lab.cmd check --peer 192.168.0.216:3306 --wait 90`
3. **재기동 복구 확인**:
   - Replica에서 `SHOW REPLICA STATUS\G` (`Slave_IO_Running: Yes`, `Slave_SQL_Running: Yes`) 확인
   - 기존 마커 행이 유지되고, Primary에 새 마커 행 INSERT 시 Replica로 자동 복제되는지 확인

---

## 7. 검증 쿼리 & 알려진 함정 (Verification & Pitfalls)
- **Replica 상태 확인**:
  ```sql
  SHOW REPLICA STATUS\G
  ```
  (`Slave_IO_Running: Yes`, `Slave_SQL_Running: Yes`, `Using_Gtid: Slave_Pos`, `Last_IO_Errno: 0`, `Last_SQL_Errno: 0`)
- **알려진 함정**:
  - `server_id`가 Primary와 Replica에서 같으면 IO 스레드가 즉시 중단됨.
  - `50-server.cnf`의 `bind-address = 127.0.0.1`을 덮어쓰지 않으면 Replica가 `3306`에 연결 실패(`Connection refused`).
