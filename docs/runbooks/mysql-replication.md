# Runbook: MySQL Primary/Replica GTID Replication (8.0)

> Ubuntu 24.04 기본 `mysql-server`(8.0) 기준 GTID(`SOURCE_AUTO_POSITION=1`) + `caching_sha2_password`(`GET_SOURCE_PUBLIC_KEY=1`) Primary/Replica 복제 런북.

---

## 1. 대상 버전 및 출처 (Sources)
- **시스템 / 버전**: MySQL `8.0` (Ubuntu 24.04 `mysql-server` 공식 패키지)
- **게스트 OS**: `ubuntu-24.04`
- **공식 문서 링크**:
  - Setting Up Replication Using GTIDs: https://dev.mysql.com/doc/refman/8.0/en/replication-gtids-howto.html
  - `CHANGE REPLICATION SOURCE TO`: https://dev.mysql.com/doc/refman/8.0/en/change-replication-source-to.html
  - `SHOW REPLICA STATUS`: https://dev.mysql.com/doc/refman/8.0/en/show-replica-status.html
- **운영 주의사항**:
  - MySQL 8.0 기본 인증 플러그인은 `caching_sha2_password`이므로 비-TLS 내부 LAN 복제 시 `GET_SOURCE_PUBLIC_KEY=1`을 지정해야 Replica IO 스레드가 정상 인증됨.
  - 두 인스턴스의 `@@server_uuid`가 반드시 서로 달라야 하며(`auto.cnf` 고유성 확인), `server_id`도 달라야 함.
- **조사 일자**: `2026-11-27`

---

## 2. 멀티 호스트 토폴로지 & Bridged LAN IP 계획

| 호스트(노트북) | VM 이름 | 역할(Group) | Bridged 고정 IP | 주요 포트 | 비고 |
|---|---|---|---|---|---|
| `playdata` (또는 호스트 A) | `mysql-primary` | `mysql_primary` | `192.168.0.219/24` | `22, 3306` | `server_id=1`, `gtid_mode=ON` |
| `playdata` (또는 호스트 B) | `mysql-replica` | `mysql_replica` | `192.168.0.220/24` | `22, 3306` | `server_id=2`, `read_only=ON`, `super_read_only=ON` |

- **공통 게이트웨이 / DNS**: `192.168.0.1` / `1.1.1.1`
- **리소스 권장**: 각 2 vCPU / 2048 MB RAM

---

## 3. 설정 선행 vs 기동 선행 원칙
- **공통 설정**: `mysql-server` 설치 → `/etc/mysql/mysql.conf.d/zz-replication.cnf` 배치(`bind-address=0.0.0.0`, `server_id`, `gtid_mode=ON`, `enforce_gtid_consistency=ON`, Replica는 `read_only=ON`, `super_read_only=ON`) → 재시작.
- **비가역 초기화 / 중복 가드**: Replica에서 `SHOW REPLICA STATUS\G`의 `Replica_IO_Running: Yes` 및 `Replica_SQL_Running: Yes`가 이미 정상이면 `CHANGE REPLICATION SOURCE TO`를 재실행하지 않음(2회차 멱등성 `changed=0`).

---

## 4. 초기 기동 및 부트스트랩 순서 (Initial Boot Order)

1. **오프라인 준비**: `.\lab.cmd up` (`mysql-primary`, `mysql-replica` OFF 생성)
2. **Step 1 — Primary 기동**: `.\lab.cmd up mysql-primary` → `.\lab.cmd check --peer 192.168.0.219:22 --wait 90` → `.\lab.cmd check mysql-primary`
3. **Step 2 — Replica 기동**: `.\lab.cmd up mysql-replica` → `.\lab.cmd check --peer 192.168.0.220:22 --wait 90` → `.\lab.cmd check mysql-replica`
4. **Step 3 — Ansible 구성 및 검증**: `.\lab.cmd configure ansible/mysql/site.yml` (2회 재실행 `changed=0` 확인)

---

## 5. 정상 종료 순서 (Full Shutdown Order)

1. **Replica 먼저 종료**: `sudo systemctl stop mysql` → `.\lab.cmd down mysql-replica`
2. **Primary 나중 종료**: `sudo systemctl stop mysql` → `.\lab.cmd down mysql-primary`

---

## 6. 전체 재기동 순서 (Restart Order)

1. **Primary 먼저 기동**: `.\lab.cmd up mysql-primary` → `.\lab.cmd check --peer 192.168.0.219:3306 --wait 90`
2. **Replica 나중 기동**: `.\lab.cmd up mysql-replica` → `.\lab.cmd check --peer 192.168.0.220:3306 --wait 90`
3. **복구 확인**: `SHOW REPLICA STATUS\G` (`Replica_IO_Running: Yes`, `Replica_SQL_Running: Yes`, `Auto_Position: 1`) + 기존/신규 마커 행 확인

---

## 7. 검증 쿼리 & 알려진 함정 (Verification & Pitfalls)
- **고유 UUID 확인**: `SELECT @@server_id, @@server_uuid;`
- **Replica 상태 확인**: `SHOW REPLICA STATUS\G`
- **알려진 함정**:
  - `GET_SOURCE_PUBLIC_KEY=1` 누락 시 `Authentication plugin 'caching_sha2_password' reported error: Authentication requires secure connection` 발생.
  - Ubuntu 24.04의 `/etc/mysql/mysql.conf.d/` 디렉터리는 알파벳 순으로 로드되므로 `60-replication.cnf`는 기본 `mysqld.cnf`(`m > 6`)의 `bind-address = 127.0.0.1`에 덮어쓰인다. `zz-replication.cnf`처럼 `mysqld.cnf`보다 뒤에 정렬되는 파일명을 사용해야 원격 3306 연결이 허용된다.
