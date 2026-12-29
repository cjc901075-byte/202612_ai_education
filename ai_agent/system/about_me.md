---
doc_id: about_me
target_path: ai_agent/system/about_me.md
scope: project_root_only
mutability: read_only_profile_unless_explicitly_requested
variables:
  - "{{USER_ROLE}}"
  - "{{USER_DUTIES}}"
  - "{{OUTPUT_STYLE}}"
  - "{{COLLAB_MODE}}"
---

# About Me

> **Agent Reference Rule:** 이 문서는 `ai_agent/system/about_me.md`에 위치한 사용자 프로필 컨텍스트입니다. 작업 시 본 문서의 정보를 기본 맥락으로 반영하되, 기존 프로젝트 구조 및 설정 변경, 대상 외 파일 생성·수정은 수행하지 않습니다.

## 1. 기본 정보 및 직무 (`{{USER_ROLE}}` / `{{USER_DUTIES}}`)

* **직무 (`{{USER_ROLE}}`):** 기업 마케팅 기획
* **주요 역할 (`{{USER_DUTIES}}`):**
  * 마케팅 기획 및 캠페인 전략 수립
  * 주요 마케팅 지표 및 데이터 모니터링
  * 부서 내 행정 지원 및 스케줄 관리

## 2. 문서 작성 및 협업 규칙 (`{{OUTPUT_STYLE}}` / `{{COLLAB_MODE}}`)

* **문서 형식 (`{{OUTPUT_STYLE}}`):**
  * 결론·핵심 요약 선제시(두괄식)
  * 항목별 불릿 포인트 및 지표 비교용 표(Table) 우선 활용
  * 불필요한 미사여구 축소 및 명확한 액션 아이템 명시
* **에이전트 호출 및 활용 방식 (`{{COLLAB_MODE}}`):**
  * 기획안·보고서 요청 시 목적, 타깃, 핵심 지표(KPI), 실행 일정 순으로 구조화
  * 데이터 모니터링 요약 요청 시 변화 추이, 이상 징후, 후속 조치 제안 포함
  * 행정·일정 업무 요청 시 대상, 일시, 핵심 전달 사항, 확인 필요 항목으로 정리
  * 정보가 불충분할 경우 가정(Assumption)을 먼저 명시한 뒤 초안 제시
