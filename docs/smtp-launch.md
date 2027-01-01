# 큐피북스 인증 메일 발송 연결 준비 (2027-01-01)

이 자료는 준비용이며 실제 SMTP 설정·이메일 발송·유료 계약은 하지 않았다.
운영 시 Supabase 프로젝트의 기본 발송 제한을 자체 SMTP로 대체한다. 결제사와 독립적인 작업이다.

## 선행 조건
- 큐피북스 소유 도메인 및 DNS 편집 권한(현재 개발 주소 qpbooks-web.vercel.app의 DNS를 임의 변경하지 않음).
- Resend 계정과 소유 도메인의 인증(가능하면 발송 전용 하위 도메인 예: mail.<승인된 도메인>).
- Resend 대시보드가 실제 발급한 SPF·DKIM 등 레코드만 정확하게 추가한다. 기존 DNS 레코드 삭제/변경은 별도 확인.
- 인증사 약관·개인정보 처리 위탁 및 보존/국외 이전 관련 검토, 비용 발생 전 운영자 승인. 무료 요금제 기준 100통/일, 3,000통/월(2027-01-01 공식 가격 페이지 확인).
- Supabase 대시보드 로그인 및 Auth 설정 접근 권한.

## SMTP 설정안 (도메인/키 승인 후)
| 설정 | 값 |
|---|---|
| Sender name | QP-BOOKS 큐피북스 |
| Sender email | auth@<인증을 완료한 발송 도메인> |
| Host | smtp.resend.com |
| Port | 465 (SSL) |
| User | resend |
| Password | 인증된 발송 도메인 범위로 제한한 Resend sending-only API key |
| 발송 제한 | 초기 사용자 수와 실제 공급사 쿼터에 맞춰 Auth Rate Limits를 조정; 회원별 재요청 제한 유지 |

API key는 Supabase의 서버 설정에만 입력한다. GitHub나 프론트엔드, 메일 템플릿, 채팅에 저장·게시하지 않는다.
기존 이메일 인증은 끄지 않는다. Resend의 메일 링크 추적을 비활성화하고 Supabase가 생성하는 인증 링크를 그대로 유지한다.

## 이메일 본문 (초안, 미설정)
- 가입 확인: `docs/auth-mail/confirm-signup.html`, 제목 [QP-BOOKS] 이메일 인증 안내
- 비밀번호 재설정: `docs/auth-mail/reset-password.html`, 제목 [QP-BOOKS] 비밀번호 재설정 안내
- 둘 다 기존 `{{ .ConfirmationURL }}`을 사용하고 운영 URL/라우팅과 실제 메일 흐름 확인 후 적용한다.
- 보안상 인증 링크/토큰을 로그·고객지원·관리자 화면에 복사하지 않는다.

## 검증 순서
1. DNS 상태가 Verified인지 확인한 후, 승인된 보내는 주소로 SMTP 연결.
2. 가입 확인 메일 1통, 비밀번호 재설정 1통, 필요한 추가 1통을 운영자가 허용한 테스트 메일주소로 보내고 수신/스팸함 및 재설정 완료를 확인.
3. 메일 도착·링크 경로·리디렉션·만료/재사용/다른 계정 차단, 실패/쿼터 및 전달 상태 확인.
4. 베타 제한을 유지하고 공급사 잔여 쿼터 및 오류를 모니터링한다. 기존 회원의 로그인 및 비밀번호 재설정 회귀 검증.
5. 장애 시 기존 SMTP 설정으로 복구하는 절차, 인증 메일 보존·개인정보 고지 수정, 발신 전용 주소 및 별도 회신 수단을 확정.

참고: https://resend.com/pricing , https://supabase.com/docs/guides/auth/auth-smtp , https://supabase.com/docs/guides/auth/rate-limits , https://supabase.com/docs/guides/auth/auth-email-templates .
