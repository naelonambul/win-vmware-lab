# Runbook: <System Name> (<Exact Version>)

> 분산 시스템을 구성·기동하기 전에 **실제 설치 버전의 공식 문서와 커뮤니티 운영 사례**를 조사해 이 문서를 먼저 작성하고, 초기 기동·전체 종료·재기동·재구축 시 이 문서를 기준으로 실행한다.

---

## 1. 대상 버전 및 출처 (Sources)
- **시스템 / 배포판**: `<예: MariaDB 11.4 Galera / Apache Hadoop 3.4 / Apache Spark 3.5>`
- **게스트 OS**: `<예: ubuntu-24.04>`
- **공식 문서 링크**:
  - `<설치/구성 문서 URL>`
  - `<부트스트랩/종료/재기동 문서 URL>`
- **커뮤니티 / 운영 주의사항 출처**:
  - `<관련 이슈/운영 사례 URL 및 핵심 요약>`
- **조사 일자**: `<YYYY-MM-DD>`

---

## 2. 멀티 호스트 토폴로지 & Bridged LAN IP 계획

| 호스트(노트북) | VM 이름 | 역할(Group) | Bridged 고정 IP | 주요 포트 | 비고 |
|---|---|---|---|---|---|
| `host-a` | `<vm-1>` | `<master / primary / ...>` | `192.168.0.x/24` | `22, ...` | |
| `host-b` | `<vm-2>` | `<worker / replica / ...>` | `192.168.0.y/24` | `22, ...` | |

- **공통 게이트웨이 / DNS**: `<예: 192.168.0.1 / 1.1.1.1>`
- **호스트 간 제약**: 각 노트북은 독립 체크아웃 + 독립 `vms.tfvars.json` + 독립 Terraform state 유지.

---

## 3. 설정 선행 vs 기동 선행 원칙
- **패키지 설치 시 자동 기동 억제 필요 여부**: `<예: 필요 (policy-rc.d / systemctl mask 등) / 불필요>`
- **설정 선행 여부**: `<설정을 먼저 완료한 뒤 서비스 기동해야 하는지, 기동 후 설정해야 하는지 명시>`
- **비가역 초기화 항목 & 중복 방지 가드**:
  - `<예: hdfs namenode -format — /data/hdfs/namenode/current/VERSION 존재 시 건너뜀>`
  - `<예: Galera 최초 bootstrap — 기존 클러스터 재합류 시 --wsrep-new-cluster 금지>`

---

## 4. 초기 기동 및 부트스트랩 순서 (Initial Boot Order)

1. **전 호스트 VM 오프라인 준비**: 각 호스트에서 `.\lab.cmd up` (OFF 상태로 생성·부트스트랩)
2. **Step 1 — `<선행 역할 VM / 호스트>`**:
   - 기동 명령: `.\lab.cmd up <vm>...`
   - 사전 설정 / 초기화: `<Ansible playbook 또는 명령>`
   - 준비 확인: `.\lab.cmd check <vm>...` / `.\lab.cmd check --peer <ip:port>` / `<서비스 Readiness 쿼리>`
3. **Step 2 — `<후속 역할 VM / 호스트>`**:
   - 선행 피어 확인: `.\lab.cmd check --peer <선행_ip:port> --wait 120`
   - 기동 명령: `.\lab.cmd up <vm>...`
   - 구성 및 합류: `<Ansible playbook 또는 명령>`
   - 준비 확인: `.\lab.cmd check <vm>...` / `<클러스터 멤버십/복제/워커 등록 확인 쿼리>`

---

## 5. 정상 종료 순서 (Full Shutdown Order)

1. `<서비스 중지 및 종료 선행 역할>`: `<서비스 stop 명령>` → `.\lab.cmd down <vm>...`
2. `<최후 종료 역할 (예: 마지막 정지 노드 기록이 필요한 마스터/프라이머리)>`: `<서비스 stop 명령>` → `.\lab.cmd down <vm>...`
- **주의**: 강제 종료(`--hard`)는 데이터/쿼럼 손상 위험이 있으므로 사용자 확인 없이 금지.

---

## 6. 전체 재기동 순서 (Restart Order)

- 초기 부트스트랩과 재기동이 다른 경우(예: Galera `safe_to_bootstrap` 노드 먼저 기동, HDFS는 포맷 없이 NameNode 기동) 반드시 차이를 명시한다.
1. `<1단계 재기동 역할 및 확인 쿼리>`
2. `<2단계 재기동 역할 및 확인 쿼리>`

---

## 7. 검증 쿼리 & 알려진 함정 (Verification & Pitfalls)
- **정상 상태 판정 명령/쿼리**:
  - `<예: SHOW STATUS LIKE 'wsrep_cluster_size';>`
  - `<예: hdfs dfsadmin -report>`
- **알려진 함정 및 복구 메모**:
  - `<실제 운영/테스트 중 발견한 이슈와 해결 방법>`
