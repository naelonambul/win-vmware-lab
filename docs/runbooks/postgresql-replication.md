# Runbook: PostgreSQL Primary/Standby Streaming Replication (16)

> Ubuntu 24.04 기본 `postgresql`(16) 기준 `pg_basebackup -R` + 물리 복제 슬롯(WAL Streaming Replication) 런북.

---

## 1. 대상 버전 및 출처 (Sources)
- **시스템 / 버전**: PostgreSQL `16` (Ubuntu 24.04 `postgresql` 공식 패키지)
- **게스트 OS**: `ubuntu-24.04`
- **공식 문서 링크**:
  - Streaming Replication: https://www.postgresql.org/docs/16/warm-standby.html#STREAMING-REPLICATION
  - `pg_basebackup` (`-R` / `-S`): https://www.postgresql.org/docs/16/app-pgbasebackup.html
  - `pg_stat_replication`: https://www.postgresql.org/docs/16/monitoring-stats.html#MONITORING-PG-STAT-REPLICATION-VIEW
- **운영 주의사항**:
  - Standby는 독립 `initdb`된 데이터 디렉터리로 Primary의 WAL을 따라갈 수 없으므로, 반드시 `postgresql` 중지 후 데이터 디렉터리를 비우고 `pg_basebackup -R`로 시드해야 함.
  - `standby.signal` 존재 여부를 가드로 두어 재실행 시 이미 구성된 Standby 데이터를 덮어쓰지 않도록 보호.
- **조사 일자**: `2026-11-27`

---

## 2. 멀티 호스트 토폴로지 & Bridged LAN IP 계획

| 호스트(노트북) | VM 이름 | 역할(Group) | Bridged 고정 IP | 주요 포트 | 비고 |
|---|---|---|---|---|---|
| `playdata` (또는 호스트 A) | `pg-primary` | `pg_primary` | `192.168.0.217/24` | `22, 5432` | `wal_level=replica`, slot `standby_slot` |
| `playdata` (또는 호스트 B) | `pg-standby` | `pg_standby` | `192.168.0.218/24` | `22, 5432` | `pg_basebackup -R`, `hot_standby=on` |

- **공통 게이트웨이 / DNS**: `192.168.0.1` / `1.1.1.1`
- **리소스 권장**: 각 2 vCPU / 2048 MB RAM

---

## 3. 설정 선행 vs 기동 선행 원칙
- **Primary**: `postgresql` 설치 → `/etc/postgresql/16/main/conf.d/60-replication.conf` 및 `pg_hba.conf`(`host replication repl 192.168.0.0/24 scram-sha-256`) 반영 후 재시작 → `repl` 계정 및 물리 슬롯 `standby_slot` 생성.
- **Standby**: `postgresql` 설치 → `standby.signal`이 없을 때만 서비스 중지 → `/var/lib/postgresql/16/main` 정리 → `pg_basebackup -h <primary> -U repl -D /var/lib/postgresql/16/main -Fp -Xs -R -S standby_slot` → 서비스 기동.
- **비가역 초기화 가드**: `/var/lib/postgresql/16/main/standby.signal` 존재 시 `pg_basebackup` 건너뜀(2회차 멱등성 `changed=0` 보장).

---

## 4. 초기 기동 및 부트스트랩 순서 (Initial Boot Order)

1. **오프라인 준비**: `.\lab.cmd up` (`pg-primary`, `pg-standby` OFF 생성)
2. **Step 1 — Primary 기동**: `.\lab.cmd up pg-primary` → `.\lab.cmd check --peer 192.168.0.217:22 --wait 90` → `.\lab.cmd check pg-primary`
3. **Step 2 — Standby 기동**: `.\lab.cmd up pg-standby` → `.\lab.cmd check --peer 192.168.0.218:22 --wait 90` → `.\lab.cmd check pg-standby`
4. **Step 3 — Ansible 구성 및 검증**: `.\lab.cmd configure ansible/postgresql/site.yml` (2회 재실행으로 `changed=0` 확인)

---

## 5. 정상 종료 순서 (Full Shutdown Order)

1. **Standby 먼저 종료**: `sudo systemctl stop postgresql` → `.\lab.cmd down pg-standby`
2. **Primary 나중 종료**: `sudo systemctl stop postgresql` → `.\lab.cmd down pg-primary`

---

## 6. 전체 재기동 순서 (Restart Order)

1. **Primary 먼저 기동**: `.\lab.cmd up pg-primary` → `.\lab.cmd check --peer 192.168.0.217:5432 --wait 90`
2. **Standby 나중 기동**: `.\lab.cmd up pg-standby` → `.\lab.cmd check --peer 192.168.0.218:5432 --wait 90`
3. **복구 확인**: Primary `pg_stat_replication` `state='streaming'`, Standby `pg_is_in_recovery()='t'` + 기존/신규 마커 행 확인

---

## 7. 검증 쿼리 & 알려진 함정 (Verification & Pitfalls)
- **Primary**: `SELECT client_addr, state, sync_state FROM pg_stat_replication;`
- **Standby**: `SELECT pg_is_in_recovery();` 및 `SELECT id, label FROM markers ORDER BY id;`
- **알려진 함정**:
  - `postgresql-16` Ubuntu 패키지는 `pg_basebackup` 시 데이터 디렉터리 권한 `0700`(`postgres:postgres`)을 요구함.
  - `standby_slot` 물리 슬롯은 Standby가 장시간 꺼져 있으면 Primary WAL이 쌓이므로 테스트 후 정리 필수.
