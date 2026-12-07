# Spec: win-vmware-lab (v0.1)

> 이 문서는 `intent.md`의 방향을 구체적인 아키텍처, CLI 계약, 설정 모델, 안전 규격으로 정의한다.
> Phase 0 핵심 아키텍처 결정(D1~D4)이 확정된 기준 문서다.

---

## 1. 시스템 아키텍처 개요

```text
[외부 클라이언트 / AI Agent]
        │
        │  SSH (Windows Native OpenSSH Server, Key Auth)
        ▼
[Windows Lab Host (Headless / Unattended)]
  ├── Host Bootstrap (PowerShell, 1회/변경 시 실행)
  │     ├── Windows OpenSSH Server (자동 기동 + 방화벽)
  │     ├── vmrest Scheduled Task (부팅 시 무로그인 S4U 자동 기동)
  │     └── 전원 정책 / VMnet 브리지 점검
  │
  ├── `lab.cmd` CLI (Windows PowerShell 5.1, JSON stdout / diagnostic stderr)
  │     ├── Config & Lock Loader (`lab.json`, `vms.tfvars.json`, `.lab.lock`)
  │     ├── Network Inspector (VMnet0/1/8 등 읽기 전용 증거 수집)
  │     ├── Terraform (`terraform.exe` + `elsudano/vmworkstation` → `vmrest` API)
  │     ├── Guest Bootstrapper (`cloud-init` NoCloud Seed ISO 생성)
  │     └── Ansible Runner (`lab configure` → Controller VM 경유 실행)
  │
  └── VMware Workstation Pro
        ├── Base Templates (Linux 배포판별 미부팅 베이스 VM)
        ├── System VM: `lab-controller` (경량 Linux Ansible 컨트롤러 VM)
        └── Workload VMs (Linux: Ubuntu / Debian / Oracle Linux 등)
              ├── NIC 0 (기본): Bridged (물리 LAN 직접 연결 — DHCP 또는 고정 IP)
              └── 추가 NIC (선택): NAT / Host-Only / Custom VMnet
```

---

## 2. 핵심 아키텍처 결정사항 (Architecture Decisions)

### D1. 메인 `lab` CLI 구현 언어/런타임 — **확정: Windows PowerShell 5.1**

- **결정**: 호스트 부트스트랩(`windows/setup.cmd` + `setup.ps1`)과 메인 `lab` CLI(`lab.cmd` + PowerShell 5.1 모듈) 모두 **Windows 기본 내장 PowerShell 5.1**로 개발한다.
- **이유**: 대상 Windows PC에 별도 런타임(PowerShell 7, Python 등)이나 빌드 툴체인 설치 없이 즉시 실행 가능하며, OpenSSH·Scheduled Tasks·방화벽·전원·NetAdapter 등 Windows 네이티브 관리와 단일 언어로 통합된다.
- **진입점**: `lab.cmd` / `setup.cmd` 얇은 래퍼가 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File ...`로 위임하여, OpenSSH 기본 셸(`cmd.exe`)에서도 실행 정책 변경 없이 바로 동작한다.
- **5.1 필수 구현 규율**:
  - **외부 의존성 0**: 설정 파일은 내장 파서로 처리 가능한 **JSON**(`lab.json`, `vms.json`) 사용.
  - **인코딩 통일**: 파일 쓰기는 `.NET [System.Text.UTF8Encoding]::new($false)`(UTF-8 No-BOM) 헬퍼 사용, `vmrest` HTTP 요청은 UTF-8 바이트 배열 및 TLS 1.2 강제.
  - **JSON 직렬화 방어**: `ConvertTo-Json`은 공통 헬퍼로 감싸 `-Depth 20` 및 단일 요소 배열 보존을 강제.
  - **stdout/stderr 엄격 분리**: 최종 JSON envelope만 `[Console]::Out.WriteLine`으로 출력하고, 모든 진단 로그는 `[Console]::Error.WriteLine`으로 분리. 중간 반환값은 `$null =` / `[void]`로 억제.
  - **파일 락**: `.NET FileStream`(`FileShare.None`) 기반 `.lab.lock` 배타적 락 구현.
- **향후 전환 여지**: CLI 계약(섹션 6)을 구현과 분리해 두어, 향후 5.1 유지보수 한계에 도달하면 동일한 CLI/JSON 계약 아래 Rust/Go 단일 `.exe`로 교체할 수 있게 한다.

### D2. VM 제어 및 상태 관리 방식 (Control Plane) — **확정: Terraform (`elsudano/vmworkstation`) + `vmrest`**

- **결정**: VM의 생성·스펙·전원·삭제 및 상태 관리는 **Windows 네이티브 `terraform.exe`** + **`elsudano/vmworkstation` 프로바이더**(`vmrest` HTTP API 연동)로 수행한다.
- **역할 분리**:
  - **Terraform**: VM 존재, 클론, CPU/메모리, 전원 상태, 선언적 `plan`/`state` 소유.
  - **PowerShell 5.1 래퍼(`lab.cmd`)**: JSON envelope 출력, 동시성 락, `vmrest` 사전 점검, `plan` 기반 파괴적 변경 차단(`--allow-destroy`), 오프라인 VMX/NIC/Seed ISO 부트스트랩(`local-exec`), 잔여 파일 정리(`cleanup`).
- **주의사항**: 커뮤니티 프로바이더의 Windows 버전 호환성을 위해 검증된 프로바이더 버전을 고정(pin)하고, Windows 경로 이스케이프 및 중복 VM 이름 방지 검사를 래퍼에서 강제한다.

### D3. 게스트 이미지 및 부트스트랩 파이프라인 — **확정: Linux Cloud Image + `cloud-init`**

- **대상 이미지**: `ubuntu-24.04`, `ubuntu-22.04`, `debian-13`, `oraclelinux-8`, `oraclelinux-9` 등 공식 Linux Cloud Image.
- **베이스 준비**: 공식 이미지 다운로드 + 체크섬 검증 → VMDK 변환 → 미부팅 Base VM 생성.
- **클론 부트스트랩**: 클론 시 NoCloud `seed.iso` (`user-data`, `meta-data`, `network-config`) 생성·마운트 → 고정 계정(`lab`), SSH 공개키, 사전 생성된 SSH 호스트 키 주입(`StrictHostKeyChecking=yes`).
- `lab-controller` VM도 동일한 Linux 베이스 파이프라인으로 생성한다.

### D4. 게스트 소프트웨어 구성(Day-2 Provisioning) 연동 — **확정: 호스트 내 전용 Ansible 컨트롤러 VM**

- **결정**: Windows PC 1대만으로 **Terraform + Ansible** 전체를 완결하기 위해, VMware Workstation 내부에 **경량 Linux 컨트롤러 VM(`lab-controller`)** 1대를 두고 `lab configure`가 해당 VM 안에서 `ansible-playbook`을 실행한다.
- **동작 방식**:
  - `lab-controller`는 `lab setup` 단계에서 준비되며, 사용자의 워크로드 VM 목록(`vms.tfvars.json`) 및 Terraform state와 분리 관리한다(`lab destroy` 시 컨트롤러 VM은 보호).
  - 모든 워크로드 VM과 동일한 기본 Bridged 네트워크(물리 LAN)에 연결되어 있어, 별도 `ProxyJump` 없이 모든 Linux 게스트에 SSH로 직접 Ansible을 실행한다.
  - `lab configure [PLAYBOOK] [options]` 실행 시 Windows 호스트가 생성된 인벤토리·SSH 키·플레이북을 컨트롤러 VM에 전달해 `ansible-playbook`을 수행하고 결과를 JSON envelope로 감싸 반환한다.

---

## 3. 호스트 무인·헤드리스 구성 명세 (Host Bootstrap)

Windows 호스트 설정은 `windows/setup.cmd` (내부적으로 `setup.ps1` 실행)로 관리한다.

### 3.1 지원 서브커맨드
- `setup.cmd Status`: 읽기 전용. 관리자 권한 불필요. 호스트 상태(OpenSSH, `vmrest`, 방화벽, 전원, VMware 설치) 점검.
- `setup.cmd Network`: 읽기 전용. 관리자 권한 불필요. VMnet 구성, 호스트 어댑터, 브리지 바인딩, NAT/DHCP 설정 수집.
- `setup.cmd Install`: **호스트 변경(관리자 권한 필요, 명시적 사용자 승인 후 실행)**.
  - Windows OpenSSH Server 설치 및 `sshd` 서비스 `Automatic` 시작 설정, 공개키 인증 구성(`administrators_authorized_keys` / 사용자 `authorized_keys`).
  - Windows 방화벽 SSH(22) 인바운드 규칙 생성 (기본값: 기본 경로의 LAN 대역으로 제한, `-AllowedRemoteAddress`로 지정 가능).
  - `vmrest` 부팅 자동 기동 Scheduled Task 등록 (`AtStartup`, S4U/무로그인 실행, 실행 시간 제한 없음, 실패 시 재시작 정책).
  - AC 전원 절전/최대절전 비활성화 (`-SkipPower`로 생략 가능).
  - 가상 어댑터의 불필요한 VMware Bridge Protocol 바인딩 정리(선택/명시적 확인).
- `setup.cmd Remove`: 등록된 태스크 및 방화벽 규칙 정리.

### 3.2 시크릿 관리 원칙
- `vmrest` API 계정(`vmrest.exe -C`로 설정)의 CLI용 복사본은 리포지토리 외부의 사용자 프로필 경로(예: `%USERPROFILE%\.config\win-vmware-lab\secrets.env` 또는 `%USERPROFILE%\.env`)에 저장한다.
- 시크릿 파일은 **파싱만 수행(실행 금지)**하며, Windows ACL로 현재 사용자 외 읽기 권한을 차단한다.
- CLI는 시크릿 값을 절대 출력하지 않으며, 비밀번호 입력이 필요한 계정 설정(`lab account`)은 대화형 터미널에서만 사용자 본인이 직접 수행한다.

---

## 4. 선언적 설정 모델 (Configuration Model)

### 4.1 설정 파일 구조
- `lab.json` (gitignored; 예시 파일 `lab.example.json` 제공):
  - `vm_root`: VM 저장 경로 (기본 `%USERPROFILE%\Documents\Virtual Machines`)
  - `private_dir`: 키/상태/임시파일 저장 경로 (기본 `%USERPROFILE%\.config\win-vmware-lab`)
  - `secrets_file`: `vmrest` 자격증명 파일 경로
  - `vmrest_url`: 기본 `http://127.0.0.1:8697/api`
  - `default_network`: 기본 네트워크 설정 (기본값: Bridged / `VMnet0` 또는 명시적 브리지 VMnet, 실제 점검 결과 기반)
  - `default_gateway` / `default_dns`: 고정 IP 사용 시 기본 게이트웨이 및 DNS (선택)
  - `default_image`: 기본 게스트 이미지
- `vms.tfvars.json` (gitignored; 예시 파일 `vms.tfvars.example.json` 제공 — PowerShell 5.1 JSON 파서와 Terraform이 변환 없이 공용으로 읽음):

```json
{
  "vms": {
    "ubuntu-app": {
      "image": "ubuntu-24.04",
      "processors": 2,
      "memory_mb": 4096,
      "disk_gb": 30,
      "groups": ["app"]
    },
    "debian-db": {
      "image": "debian-13",
      "processors": 4,
      "memory_mb": 8192,
      "disk_gb": 60,
      "groups": ["db"],
      "ip": "192.168.1.50/24",
      "gateway": "192.168.1.1",
      "dns": ["1.1.1.1"]
    }
  }
}
```

### 4.2 Linux 게스트 이미지 프로필
각 지원 이미지는 프로필로 정의된다.

| 필드 | 설명 |
|---|---|
| `id` | 이미지 식별자 (예: `ubuntu-24.04`, `ubuntu-22.04`, `debian-13`, `oraclelinux-8`, `oraclelinux-9`) |
| `guest_os` | VMware VMX `guestOS` 값 (예: `ubuntu-64`, `debian12-64`, `oraclelinux8-64`, `oraclelinux9-64`) |
| `guest_user` | 기본 랩 계정 (`lab`, SSH 공개키 + 비밀번호 없는 sudo) |
| `readiness_check` | SSH 접속 + `cloud-init status --wait` 완료 확인 |

---

## 5. 네트워크 모델 및 안전 가드

1. **네트워크 사전 점검 필수**: `setup`이나 `up` 전에 `lab network`로 호스트의 모든 VMnet(VMnet0/1/8 등), 물리 어댑터, VMware Bridge Protocol 바인딩, DHCP/NAT 설정을 읽기 전용으로 수집한다.
2. **네트워크 자동 리셋 금지**: VMware Virtual Network Editor 설정을 자동으로 초기화하거나 임의로 덮어쓰지 않는다.
3. **Bridged 기본 모델**:
   - 모든 VM(워크로드 VM 및 `lab-controller`)은 기본적으로 **단일 Bridged NIC**(`VMnet0` 또는 `lab.json`에 지정된 브리지 VMnet)를 사용한다.
   - `ip`를 생략하면 LAN DHCP를 사용하고, `ip`(+ `gateway`, `dns`)를 지정하면 고정 IP로 부트스트랩한다.
   - 격리된 내부망이나 별도 NAT가 필요한 경우에만 선택적으로 추가 NIC(Host-Only / NAT / Custom VMnet)를 선언할 수 있다.
4. **브리지 어댑터 안전 가드**:
   - `VMnet0`이 `Automatic`일 때 가상 어댑터(VPN/가상 스위치 등)로 잘못 브리지될 위험이 있으므로, `lab network`에서 실제 물리 어댑터 바인딩을 확인한다. 물리 브리지 대상이 불명확하면 자동 진행하지 않고 증거를 보여준 뒤 사용자 확인을 받는다.
   - 기존 VM의 실제 VMX 네트워크 구성과 선언된 네트워크 설정이 다르면 `network_vnet_mismatch`로 `up`을 차단하고 오프라인 수정을 안내한다.
5. **게스트 IP 확인**:
   - 고정 IP VM은 선언된 IP를 사용하며, DHCP VM은 `vmrest` 게스트 IP 조회(VMware Tools) 또는 MAC 기반 LAN ARP 테이블 매칭으로 확인한다.

### 5.1 멀티 호스트 분산 클러스터 및 사전 조사 기반 운영 절차
여러 Windows 노트북/PC가 동일 물리 LAN(Bridged `VMnet0`) 위에서 하나의 분산 시스템(MariaDB 클러스터, Hadoop, Spark, 로드밸런서 등)을 구성할 때 다음 규칙을 따른다.

1. **사전 조사 우선 (No Assumed Order)**:
   - 어떤 분산 시스템이든 VM을 기동하거나 서비스를 구성하기 전에, **실제 설치할 버전의 공식 문서와 커뮤니티(운영 사례/주의사항)를 먼저 조사**해 아래 항목을 문서로 확정한다:
     - **설정 선행 vs 기동 선행**: 패키지 설치 시 자동 기동을 막고 설정을 먼저 마친 뒤 기동해야 하는지, 기동 후 설정해야 하는지
     - **역할별 기동·초기화 순서**: 마스터 선행인지, 슬레이브/워커/저널·쿼럼 노드 선행인지, 동시 기동이 필요한지
     - **전체 종료 순서 및 재기동 순서**
     - **준비 상태(Readiness) 확인 쿼리/포트**
   - 조사와 절차 기록 없이 임의 순서로 구성·기동하지 않으며, 조사 결과는 **`docs/runbooks/<system>.md`**([docs/runbooks/TEMPLATE.md](docs/runbooks/TEMPLATE.md) 기준)에 저장해 초기 기동·재기동·재구축 시 재사용한다.
   - 비가역 초기화(`hdfs namenode -format`, 클러스터 최초 bootstrap 등)에는 중복 실행 방지 가드를 둔다.
2. **호스트별 독립 상태 + 공통 Bridged LAN 토폴로지**:
   - 각 노트북은 독립된 체크아웃, `lab.json`, `vms.tfvars.json`, Terraform state를 유지한다(1 호스트 = 1 상태).
   - 클러스터 노드는 Bridged LAN 고정 IP(`ip`, `gateway`, `dns`)를 할당해 호스트 간 IP 충돌 없이 직접 통신한다.
3. **역할별 선택 기동·종료 지원**:
   - 새 VM은 `lab up`으로 OFF 상태로 생성·부트스트랩하고, 조사로 확정된 순서에 따라 `lab up <vm>...` / `lab down <vm>...`으로 역할별 선택 기동·종료를 수행한다(미선택 VM의 현재 전원은 유지).
4. **크로스 호스트 피어 부팅·준비 확인 (`lab check --peer`)**:
   - Bridged LAN에서 타 노트북의 선행 노드(마스터/슬레이브/쿼럼 등)가 부팅 및 서비스 포트(예: SSH `22`, MariaDB `3306`, Spark `7077`, HDFS `9000` 등)를 열었는지 확인한 뒤 다음 단계를 진행한다.
   - `lab check --peer <host:port>... [--wait <sec>]`로 로컬 VM뿐 아니라 타 호스트 피어의 TCP/포트 준비 상태를 JSON envelope로 검증한다(Phase 3).

---

## 6. AI 에이전트 친화적 CLI 계약 (CLI Contract)

### 6.1 명령어 체계
| 명령어 | 락 | Dry-run | 설명 |
|---|---|---|---|
| `lab describe --json` | X | - | 명령어·인자·에러 코드·JSON 스키마 자가 문서화 |
| `lab network` | X | - | VMware 네트워크(VMnet) 읽기 전용 진단 |
| `lab status` | X | - | 호스트/`vmrest`/베이스/VM 전원 및 경고 상태 조회 |
| `lab account` | X | - | 대화형 터미널에서 `vmrest` 시크릿 파일 설정/ACL 잠금 |
| `lab setup [--image <id>] [--recreate]` | O | X | 베이스 이미지 다운로드/검증, 미부팅 베이스 VM 및 `lab-controller` 준비 |
| `lab up [<vm>...] [--all] [--allow-destroy]` | O | O | 선언된 VM 생성·부트스트랩(기본 OFF), `--all` 또는 이름 지정 시 기동. 기존 VM 전원 유지. 삭제/교체 포함 시 `--allow-destroy` 필수 |
| `lab configure [PLAYBOOK] [--context <dir>] [--] [options]` | O | X | `lab-controller` VM을 통해 기동 중인 워크로드 VM에 `ansible-playbook` 실행 (`--context` 지정 시 `.git` 제외 상위 디렉터리 스테이징 및 `lab_context_dir` 변수 전달) |
| `lab down (<vm>... \| --all) [--hard]` | O | O | 정상 종료(OS shutdown 후 `vmrest` poweredOff 확인). `--hard`는 강제 종료 |
| `lab destroy --confirm=<names>` | O | O | 상태 내 모든 VM을 명시적 이름 확인 후 삭제 및 디렉터리/등록 정리 |
| `lab cleanup` | O | X | 중단·실패한 삭제 작업의 잔여물 재정리 |
| `lab inventory [--format json\|ansible]` | X | - | 현재 기동 중인 VM의 접속 정보/그룹 출력 |
| `lab check [<vm>...]` | X | - | 기동 중인 VM의 SSH 및 부트스트랩 준비 상태 검증 |

### 6.2 JSON Envelope 규격 (stdout)
모든 `lab` 명령은 **stdout에 정확히 하나의 JSON 객체**만 출력하며, 진행 로그와 도구 출력은 **stderr**로 분리한다.

```json
{
  "ok": true,
  "command": "status",
  "changed": false,
  "data": {},
  "warnings": [
    { "code": "vm_power_unknown", "message": "...", "vm": "debian-db" }
  ],
  "error": null
}
```

- `ok`는 `error == null`일 때만 `true`.
- `changed`는 상태 변경을 시도했음을 의미(부분 변경 포함 가능하므로 `ok`와 함께 해석).

### 6.3 표준 종료 코드 및 에러 코드
| Exit Code | Error Code | 의미 및 다음 행동 |
|---|---|---|
| `0` | `null` | 성공 (진단 명령 `status`는 경고가 있어도 호스트 점검 통과 시 0 반환) |
| `1` | `guest_not_ready`, `runtime_error` | 게스트 준비 실패 또는 런타임 오류 (stderr 및 `status` 확인) |
| `2` | `usage_error`, `config_error`, `unknown_vm` | 잘못된 인자, 설정 오류, 알 수 없는 VM 이름 |
| `3` | `secrets_missing`, `vmrest_auth`, `needs_user` | 인증/권한/대화형 터미널 필요 (사용자 개입 요청) |
| `4` | `lock_held`, `vmrest_unreachable` | 일시적 차단(다른 실행 중 락 점유, `vmrest` 미응답) |
| `5` | `plan_destroy_refused`, `config_change_requires_off`, `network_vnet_mismatch`, `vm_power_unknown` | 안전 가드 차단 (사용자 확인 또는 오프라인 조치 필요) |
| `130` / `143` | `runtime_error` | SIGINT / SIGTERM 중단 |

### 6.4 파괴적 작업 및 동시성 규칙
- 파괴적 작업(`up --allow-destroy`, `down --hard`, `destroy --confirm=...`)은 동일한 옵션으로 `--dry-run`을 먼저 검토하는 것을 표준 워크플로로 한다.
- 실행 중인 VM의 하드웨어/설정 변경(전원 제외)은 `config_change_requires_off`로 차단한다.
- 상태를 변경하는 모든 명령은 `.lab.lock`을 획득하며, 중복 실행 시 대기하지 않고 `lock_held`(exit 4)로 즉시 실패한다.
- SSH 접속은 호스트 키 검증을 전역 비활성화하지 않고(`StrictHostKeyChecking=yes`), 클론별 사전 생성/핀닝된 키를 사용한다.

---

## 7. 단계별 개발 로드맵 (Phased Roadmap)

- **Phase 0 — 설계 확정 (완료)**
  - D1(PowerShell 5.1), D2(Terraform + `vmrest`), D3(Linux Cloud Image + `cloud-init`), D4(호스트 내 Ansible 컨트롤러 VM), Bridged 기본 네트워크, JSON 설정 포맷(`lab.json`, `vms.tfvars.json`) 확정 완료.
- **Phase 1 — 호스트 부트스트랩 & 읽기 전용 진단**
  - `windows/setup.cmd` + `setup.ps1` (`Status`, `Network`, `Install`, `Remove`).
  - `lab describe --json`, `lab network`, `lab status`, `lab account`.
  - 무로그인 재부팅 후 원격 SSH + `vmrest` 응답 검증.
- **Phase 2 — Linux 게스트 전체 라이프사이클 & Ansible 연동**
  - Linux 클라우드 이미지 베이스 및 `lab-controller` 준비(`lab setup`).
  - `up`, `configure`, `down`, `destroy`, `cleanup`, `inventory`, `check` 및 `--dry-run`/락/안전 가드 구현.
- **Phase 3 — 멀티 호스트 분산 클러스터 & 운영 고도화**
  - 크로스 호스트 피어 부팅·포트 준비 확인 (`lab check --peer <ip:port>... [--wait <sec>]`).
  - 선택적 추가 NIC(Host-Only/NAT/Custom VMnet) 지원 및 네트워크 불일치 가드 고도화.
  - 멀티 VM·고정 IP·안전 가드(`--allow-destroy`, `config_change_requires_off`, `network_vnet_mismatch`) 및 무로그인 재부팅 E2E 검증.
  - `win-vmware-lab` 운영 에이전트 스킬(`SKILL.md` + 공식 문서/커뮤니티 사전 조사 기반 분산 시스템 운영 가이드) 작성.
