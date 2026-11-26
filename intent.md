# Intent: win-vmware-lab

## 1. 프로젝트 개요

`win-vmware-lab`은 **Windows 네이티브 환경에서** Windows PC를 **무인(unattended)·헤드리스(headless) VMware Workstation 랩 호스트**로 구축하고 운영하는 프로젝트다.

외부 머신이나 로컬의 사용자 또는 AI 에이전트가 Windows 호스트에 SSH로 접속해, 단일 JSON 기반 CLI로 **Linux 게스트 VM(Ubuntu, Debian, Oracle Linux 등)**을 선언적으로 생성·기동·구성·종료·폐기할 수 있는 안전하고 재현 가능한 랩 기반을 제공하는 것이 목표다.

---

## 2. 배경 및 문제의식 (Why)

VMware Workstation을 로컬 테스트 랩으로 사용할 때 흔히 겪는 문제는 다음과 같다.

- **GUI·대화형 세션 의존성**: VM 생성·네트워크 설정·부팅이 수동 GUI 조작이나 로컬 로그인 세션에 묶여 있어, 재부팅 후 원격에서 무인으로 운영하기 어렵다.
- **재현성과 정리의 어려움**: 수동으로 만든 VM과 스냅샷, 네트워크 설정이 쌓이면서 호스트 상태가 흐트러지고, 삭제 시 잔여 파일이나 등록 정보가 남기 쉽다.
- **초기 프로비저닝 파편화**: 배포판별 클라우드 이미지 준비, `cloud-init` 설정, SSH 키/호스트 키 핀닝, Ansible 인벤토리 구성을 매번 수동으로 반복하기 번거롭다.
- **원격 자동화 및 AI 에이전트 친화성 부족**: 사람용 텍스트 출력과 암묵적 동작 위주의 스크립트는 AI 에이전트가 안전하게 계획·실행·오류 복구를 판단하기 어렵다.

`win-vmware-lab`은 Windows 네이티브 구성 요소(OpenSSH Server, Scheduled Tasks, 네이티브 CLI/PowerShell, VMware Workstation)만으로 이 문제를 일관되게 해결하는 견고하고 단순한 무인 VM 랩 호스트를 지향한다.

---

## 3. 핵심 설계 원칙 (Core Principles)

1. **Windows-Native First**
   - 별도의 중간 계층 없이 Windows 호스트의 네이티브 기능(Windows OpenSSH Server, Scheduled Tasks, PowerShell/네이티브 바이너리, VMware Workstation `vmrest`/`vmrun`)만으로 완결한다.
   - 설치·운영·디버깅 경계를 단일 OS 안으로 단순화한다.

2. **Unattended & Headless First (무인·헤드리스 최우선)**
   - Windows 재부팅 후 **아무도 로그인하지 않은 상태(nobody logged on)**에서도 SSH 접속과 VMware 제어 API(`vmrest`)가 자동으로 준비되어야 한다.
   - GUI 조작이나 대화형 로그인 세션에 의존하지 않는다.
   - 전원/절전 정책, 방화벽 규칙 등 무인 운영에 필요한 호스트 설정을 명시적·재현 가능하게 관리한다.

3. **Declarative Linux Guest Lifecycle (선언적 Linux 게스트 관리)**
   - Ubuntu, Debian, Oracle Linux 등 공식 Linux 클라우드 이미지를 기반으로 미부팅 베이스 VM을 준비하고, 클론 시 `cloud-init`으로 계정·SSH 키·네트워크를 자동 구성한다.
   - Terraform(VM 존재/전원)과 Ansible(게스트 소프트웨어 구성)의 역할을 명확히 분리한다.

4. **AI-Agent-First CLI Contract (AI 에이전트 친화적 인터페이스)**
   - 모든 CLI 명령은 **stdout에 단일 JSON envelope**, **stderr에 진단 로그**를 출력한다.
   - 성공/실패 여부, 변경 시도 여부(`changed`), 구조화된 에러 코드(`error.code`), 종료 코드, 복구 힌트(`hint`)를 일관되게 제공한다.
   - CLI 자체가 자신의 명세를 출력(`describe --json`)할 수 있어 에이전트가 추측 없이 호출할 수 있다.

5. **Safety & Observability over Magic (안전성과 관측 가능성 우선)**
   - 파괴적 작업(VM 삭제/교체, 강제 종료, 베이스 재생성)은 `--dry-run` 미리보기와 명시적 확인 없이는 절대 실행하지 않는다.
   - VMware 네트워크 설정을 임의로 초기화하지 않으며, 변경 전 항상 읽기 전용 점검으로 실제 호스트 증거를 먼저 수집한다.
   - 상태 불일치나 부분 실패 시 자동으로 덮어쓰거나 재시도하지 않고, 상태를 보고하고 사용자 판단을 구한다.
   - 시크릿(API 비밀번호, SSH 개인키 등)은 절대 stdout/로그/Git에 노출하지 않는다.

---

## 4. 대상 사용자 및 주요 시나리오

- **원격 개발자 / 인프라 엔지니어**: 다른 PC에서 **한 대 또는 여러 대의 Windows 노트북/PC**를 헤드리스 하이퍼바이저처럼 SSH로 제어하며, 동일 Bridged LAN 위에서 멀티 호스트·멀티 VM 분산 테스트 환경을 구축·폐기.
- **AI 코딩/운영 에이전트**: 정형화된 CLI 계약과 안전 가드를 통해, 대상 분산 시스템의 공식 문서·커뮤니티를 먼저 조사해 확정된 절차(설정 선행 여부, 역할별 기동·초기화·종료 순서)대로 사람의 승인 하에 여러 호스트의 VM을 운영·검증·정리.
- **주요 워크로드**:
  - **여러 노트북에 분산 배치된 멀티 VM 클러스터**: MariaDB 클러스터/복제, Hadoop 클러스터, Spark 클러스터, 로드밸런서 등 부하분산·분산처리 시스템
  - Bridged LAN 기반 크로스 호스트 부팅/준비 확인 및 조사된 절차에 따른 역할별 선택 기동·구성·종료 검증
  - Terraform + Ansible 기반 인프라 및 서비스 배포 테스트

---

## 5. 범위 및 비목표 (Scope & Non-Goals)

### In Scope
- Windows 호스트 무인·헤드리스 부트스트랩 (OpenSSH Server, `vmrest` 부팅 자동기동, 방화벽, 전원 정책)
- VMware Workstation 네트워크(VMnet) 읽기 전용 진단 및 검증 (Bridged 기본)
- Linux 베이스 이미지 및 전용 Ansible 컨트롤러 VM(`lab-controller`) 준비·관리
- 선언적 멀티 VM 라이프사이클 관리 (생성, 역할별 선택 기동·종료, 삭제, 잔여물 정리)
- 게스트 초기 부트스트랩 (계정, SSH 키/호스트 키 핀닝, 호스트명, DHCP/고정 IP) 및 인벤토리 출력
- 멀티 호스트 분산 클러스터를 위한 크로스 호스트 피어 부팅·준비 확인 및 역할별 선택 제어 지원
- AI 에이전트 친화적 JSON CLI, 동시성 락, `--dry-run`, 안전 가드

### Non-Goals
- VMware vSphere / ESXi / Proxmox 등 엔터프라이즈 하이퍼바이저 관리
- 데스크톱 GUI 앱 또는 웹 대시보드 제공 (CLI 및 원격 자동화 우선)
- 호스트의 기존 일반 VM이나 사용자가 수동 구성한 VMware 네트워크를 임의로 수정/초기화하는 기능
- 특정 애플리케이션 스택(예: 특정 DB나 웹앱)에 종속된 오케스트레이션 (랩은 범용 VM 기반만 제공)

---

## 6. 성공 기준 (Success Criteria)

1. **무로그인 부팅 검증**: Windows 호스트를 재부팅하고 로컬 로그인을 하지 않은 상태에서, 원격 SSH 접속 및 `status` 명령이 정상(exit 0) 응답한다.
2. **Linux 게스트 E2E**: 선언 파일로 Linux VM을 생성 → 기동 → SSH 준비 확인 → Ansible 구성(멱등성 포함) → 정상 종료 → 삭제까지 잔여 파일/등록 누수 없이 완료된다.
3. **멀티 호스트 분산 클러스터 운영 검증**: 여러 노트북에 걸쳐 Bridged LAN 고정 IP로 분산 VM을 배치하고, 공식 문서·커뮤니티로 사전 확인된 절차(설정 선행 여부, 역할별 기동·초기화·종료 순서)와 타 호스트 피어 부팅·준비 확인을 거쳐 안전하게 운영한다.
4. **에이전트 안전 계약 검증**: `--dry-run`, 파괴적 변경 차단, 락 충돌 감지, 구조화된 JSON 에러 응답이 문서화된 규격대로 동작한다.
