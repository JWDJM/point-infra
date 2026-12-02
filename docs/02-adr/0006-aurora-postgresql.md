# ADR-0006: Aurora PostgreSQL 채택
- 상태: Superseded by ADR-0013 (Main DB) · 날짜: 2026-11-05
- 근거 정정: 2026-12-01 — 실습·학습·포트폴리오를 이유로 든 서술을 삭제·수정 (#129). 결정 내용은 바꾸지 않음

## 결정
Main DB는 **Aurora PostgreSQL**, DR DB는 **Cloud SQL for PostgreSQL**.

## 이유
| 기준 | PostgreSQL | MySQL |
|---|---|---|
| 양 클라우드 관리형 지원 | ✅ Aurora / Cloud SQL | ✅ Aurora / Cloud SQL |
| Debezium 논리 복제 | pgoutput 내장, Publication으로 테이블 선택 | binlog 기반, 가능 |
| 원장 모델 적합성 (제약조건, 트랜잭션) | 우수 | 양호 |
| 동일 엔진 양쪽 사용 → DR 시 SQL 호환 | ✅ | ✅ |

- Aurora vs RDS: 스토리지 자동 확장, 빠른 장애조치, 읽기 복제본 확장. **RDS PostgreSQL Multi-AZ**로 대체해도 설계는 같다.
- 두 클라우드 모두 **같은 메이저 버전**으로 고정한다.
