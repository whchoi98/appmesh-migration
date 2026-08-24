# Changelog

<a href="#english"><img src="https://img.shields.io/badge/lang-English-blue.svg" alt="English"></a>
<a href="#korean"><img src="https://img.shields.io/badge/lang-한국어-red.svg" alt="Korean"></a>

---

<a id="english"></a>

# English

All notable changes to this project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Blue/green migration orchestration script with plan/apply lifecycle, step detection,
  placeholder guards, and automatic blue fallback (`scripts/migrate.sh`)
- Full-teardown rollback script with fail-closed gates and bounded finalizer waits (`scripts/rollback.sh`)
- Read-only shell migration dashboard with live traffic-path visualization (`scripts/migration-dashboard.sh`)
- Lattice→Pod re-encryption stack for end-to-end TLS (`bluegreen/07-backend-tls.yaml.tpl`,
  `bluegreen/create-backend-tls-cert.sh`)
- sigv4-proxy auto-injection with webhook safety patches and injection-gap detector (`sigv4-inject/`)
- Parameterized zero-downtime cutover measurement tool with failure-index reporting
  (`scripts/measure-cutover.sh`); full cycle verified live (rollback → migrate →
  300-request zero-failure measurement → auth → e2e TLS)
- Dashboard enhancements: dynamic IAM-auth state on the GREEN path and stale sigv4
  `--host` detection after route recreation
- Claude Code project structure: root/module CLAUDE.md, hooks, skills, commands, agents,
  architecture doc, ADRs, runbook, reference docs, and harness test suite

### Changed
- Gateway listeners reorganized to `http:80` / `https:443` (Terminate, no ACM) / `tls:8443` (Passthrough)
- `switch-edge.sh` now switches every running edge pod (was: arbitrary single pod)

<!-- Reference links: git remote 설정 후 GitHub compare URL 추가 -->

---

<a id="korean"></a>

# 한국어

이 프로젝트의 모든 주요 변경 사항은 이 파일에 기록됩니다.
이 문서는 [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)를 기반으로 하며,
[Semantic Versioning](https://semver.org/spec/v2.0.0.html)을 따릅니다.

## [Unreleased]

### Added
- plan/apply 라이프사이클, 단계 감지, 플레이스홀더 가드, blue 자동 복귀를 갖춘
  blue/green 마이그레이션 오케스트레이션 스크립트 (`scripts/migrate.sh`)
- fail-closed 게이트와 유한 finalizer 대기를 갖춘 전체 철거 원복 스크립트 (`scripts/rollback.sh`)
- 트래픽 경로 실시간 시각화를 제공하는 읽기 전용 셸 대시보드 (`scripts/migration-dashboard.sh`)
- end-to-end TLS 를 위한 Lattice→Pod 재암호화 스택 (`bluegreen/07-backend-tls.yaml.tpl`,
  `bluegreen/create-backend-tls-cert.sh`)
- 웹훅 안전장치 패치와 주입 누락 탐지기를 갖춘 sigv4-proxy 자동 주입 (`sigv4-inject/`)
- 실패 인덱스 보고를 갖춘 무중단 전환 측정 도구 (`scripts/measure-cutover.sh`);
  전체 사이클 라이브 검증 완료 (원복 → 마이그레이션 → 300요청 무실패 실측 → 인증 → e2e TLS)
- 대시보드 보강: GREEN 경로의 IAM 인증 상태 동적 표시, Route 재생성 후 sigv4
  `--host` 스테일 감지
- Claude Code 프로젝트 구조: 루트/모듈 CLAUDE.md, hooks, skills, commands, agents,
  아키텍처 문서, ADR, 런북, 레퍼런스 문서, 하네스 테스트 스위트

### Changed
- Gateway 리스너를 `http:80` / `https:443`(Terminate, ACM 불필요) / `tls:8443`(Passthrough) 으로 재편
- `switch-edge.sh` 가 실행 중인 모든 edge pod 를 전환 (이전: 임의 단일 pod)

<!-- Reference links: git remote 설정 후 GitHub compare URL 추가 -->
