# Runbook: Oracle Database 19c EE (Physical Standby Data Guard)

> Oracle Linux 8 (`oraclelinux-8`) + Oracle Database `19c EE` RPM (`oracle-database-ee-19c-1.0-1.x86_64.rpm`) 기준 Primary/Physical Standby Data Guard 런북. RMAN Active Database Duplication(`DUPLICATE TARGET DATABASE FOR STANDBY FROM ACTIVE DATABASE`)과 systemd 기동/종료 유닛으로 재기동 복구와 멱등성을 검증한다.

---

## 1. 대상 버전 및 출처 (Sources)
- **시스템 / 버전**: Oracle Database `19c` Enterprise Edition (`19.3` RPM) + `oracle-database-preinstall-19c`
- **게스트 OS**: `oraclelinux-8`
- **공식 문서 링크**:
  - Oracle Database 19c RPM-Based Installation: https://docs.oracle.com/en/database/oracle/oracle-database/19/ladbi/installing-oracle-database-using-rpm-packages.html
  - Creating a Physical Standby with RMAN Active Duplication: https://docs.oracle.com/en/database/oracle/oracle-database/19/sbydb/creating-oracle-data-guard-physical-standby.html
- **로컬 설치 파일 요구사항**:
  - 호스트에서 `oracle-database-ee-19c-1.0-1.x86_64.rpm`을 각 VM의 `/tmp/oracle-database-ee-19c-1.0-1.x86_64.rpm`으로 스테이징한 뒤 플레이북을 실행한다(저장소에는 대용량 상용 바이너리를 포함하지 않음).
- **조사 일자**: `2026-11-27`

---

## 2. 멀티 호스트 토폴로지 & Bridged LAN IP 계획

| 호스트(노트북) | VM 이름 | 역할(Group) | Bridged 고정 IP | 주요 포트 | DB_UNIQUE_NAME |
|---|---|---|---|---|---|
| `playdata` (또는 호스트 A) | `oracle-primary` | `oracle_primary` | `192.168.0.229/24` | `22, 1521` | `ORCL_PRIM` |
| `playdata` (또는 호스트 B) | `oracle-standby` | `oracle_standby` | `192.168.0.230/24` | `22, 1521` | `ORCL_STBY` |

- **공통 게이트웨이 / DNS**: `192.168.0.1` / `1.1.1.1`
- **리소스 권장**: 각 2 vCPU / 6144 MB RAM / `disk_gb: 45` (2 GB 스왑 포함)

---

## 3. 설정 선행 vs 기동 선행 원칙
- **공통 설정**: `/etc/hosts` 등록 → 2 GB 스왑 및 방화벽(1521/tcp) 설정 → `oracle-database-preinstall-19c` 및 `oracle-database-ee-19c` RPM 설치 → 정적 `listener.ora` + `tnsnames.ora` 배치 및 리스너 기동.
- **비가역 초기화 / 중복 가드**:
  - Primary DBCA 생성은 `/opt/oracle/oradata/ORCL/system01.dbf` 부재 시 1회만 수행.
  - Primary Data Guard 설정은 `/opt/oracle/oradata/ORCL/.dg_primary_configured` 부재 시 1회만 수행.
  - Standby RMAN Active Duplication은 `/opt/oracle/oradata/ORCL/.dg_standby_configured` 부재 시 1회만 수행.

---

## 4. 초기 기동 및 부트스트랩 순서 (Initial Boot Order)

1. **베이스 이미지 준비**: `.\lab.cmd setup --image oraclelinux-8`
2. **오프라인 준비**: `.\lab.cmd up`
3. **Step 1 — Primary/Standby 기동 및 RPM 스테이징**: `.\lab.cmd up oracle-primary`, `.\lab.cmd up oracle-standby` → 각 VM `/tmp/oracle-database-ee-19c-1.0-1.x86_64.rpm` 복사
4. **Step 2 — Ansible 구성 및 멱등성 확인**: `.\lab.cmd configure ansible/oracle19c/site.yml` (2회 재실행 `changed=0` 확인)

---

## 5. 정상 종료 순서 (Full Shutdown Order)

1. **Standby 먼저 종료**: `sudo systemctl stop oracle-db oracle-listener` → `.\lab.cmd down oracle-standby`
2. **Primary 나중 종료**: `sudo systemctl stop oracle-db oracle-listener` → `.\lab.cmd down oracle-primary`

---

## 6. 전체 재기동 순서 (Restart Order)

1. **Primary 먼저 기동**: `.\lab.cmd up oracle-primary` → `.\lab.cmd check --peer 192.168.0.229:1521 --wait 120`
2. **Standby 나중 기동**: `.\lab.cmd up oracle-standby` → `.\lab.cmd check --peer 192.168.0.230:1521 --wait 120`
3. **복구 확인**: Primary에서 로그 스위치 및 마커 삽입 후 Standby `v$archived_log`(`applied='YES'`) 시퀀스 증가 및 `OPEN READ ONLY`로 실제 복제 행 확인.

---

## 7. 검증 쿼리 & 알려진 함정 (Verification & Pitfalls)
- **Primary/Standby 역할 및 적용 시퀀스 확인**:
  - `SELECT database_role, open_mode FROM v$database;`
  - `SELECT process, status, sequence# FROM v$managed_standby WHERE process LIKE 'MRP%';`
  - `SELECT MAX(sequence#) FROM v$archived_log WHERE applied='YES';`
- **알려진 함정**:
  - Oracle Linux 8에서 19.3 DBCA 실행 시 OS 호환성 경고를 피하려면 `CV_ASSUME_DISTID=OEL7.6`을 환경 변수로 지정해야 한다.
  - RMAN Active Duplication 시 Standby 인스턴스가 `NOMOUNT` 상태이므로 `listener.ora`에 정적 `SID_LIST_LISTENER`를 등록하고 `tnsnames.ora`에 `(UR=A)`를 지정해야 보조 인스턴스 접속이 성공한다.
