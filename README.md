# 판다산다 (PANDASANDA)

팔 땐 **판다**, 살 땐 **산다**. 공구부터 기계까지, 산업용품 신품·중고 거래를 사진 한 장으로 쉽고 빠르게.

## 화면
| URL | 파일 | 내용 |
|---|---|---|
| `/` | `index.html` | 판다/산다 큰 버튼 + 방금 올라온 물건 |
| `/sell` | `sell.html` | 사진 → AI 인식 → 가격(시세 추천) → 설명(선택) → 지역(GPS) → 등록 |
| `/buy` | `buy.html` | 검색 + 카테고리 칩 + 당근식 목록 |
| `/product/:id` | `product.html` | 사진 슬라이드, 가격, 찜·상품 문의(Q&A)·결제하기 |
| `/qna` | `qna.html` | 상품 문의함: 받은 문의(답하기) / 내가 한 문의(답변 확인). 탭바 '문의' (옛 `/chat` 주소는 여기로 넘김) |
| `/mypage` | `mypage.html` | 내 물건(판매중·판매완료), 통계, 찜 |
| `/login` | `login.html` | 이메일 로그인/가입 한 화면 |
| `/support`, `/support/:id` | `support.html` | 정부 지원사업 공고 (기업마당에서 매일 2번 자동 수집, 마감 임박순·분야·지역 필터) |
| `/community`, `/community/:id`, `/community/write` | `community.html` | 이야기: 당근 동네생활처럼 묻고 수다 떠는 곳 (주제 4개, 내 동네 글만 보기, 공감·댓글·신고, 댓글 달리면 웹 푸시) |
| `/diagnose` | `diagnose.html` | 지원사업 30초 진단: 업종·지역·규모·업력 → 맞춤 공고 (익명은 3건만, 로그인하면 전부 + 답 저장 + 마감 알림 자동 설정). 홈·지원사업 목록·지역별 모아보기에서 띠로 연결 |
| `/price/:item` | `api/seo.js` | 품목별 시세 (예: `/price/에어콤프레샤`): 등록 매물 가격의 가운데 50% 범위, 판매 중·판매 완료 매물 |
| `/buy/c/:cat`, `/buy/area/:area[/:cat]` | `api/seo.js` | 카테고리·지역(시·군·구)별 매물 (예: `/buy/area/분당구/산업기계`) |
| `/support/weekly` | `api/seo.js` | 이번 주(오늘~7일 뒤) 마감 지원사업 + 지난 일주일 새 공고. 데이터는 `/support/weekly.json` |
| `/weekly-card` | `weekly-card.html` | 운영자용: 주간 카드 이미지(1080×1350) 저장 + 블로그·카페·카톡 채널용 글 복사 (채널별 UTM 자동) |
| `/unsubscribe` | `unsubscribe.html` | 이메일 수신거부 (메일의 링크, 로그인 없이) |
| `/events`, `/events/:id` | `support.html` | 교육·세미나·전시회·설명회 (기업마당 행사정보, 같은 함수가 같이 수집) |
| `/pay-seller` | `pay-seller.html` | 안전결제 판매자 신청 (사업자 인증 + 통신판매업 신고 확인) |
| `/biz-premium?id=` | `biz-premium.html` | 업체 플랜(무료·프로·비즈)·이용권 주문, 입금 안내, 결제 내역, 추천 물건 고르기 |
| `/admin/billing` | `billing-admin.html` | 운영자: 입금 확인·연결, 세금계산서 재발행, 환불, 광고 등록·계약 주문, 광고 문의 |
| `/ads` | `ads.html` | 광고 안내 + 문의 양식 |
| `/admin/blog` | `blog-admin.html` | 운영자: 네이버 블로그 글 (자동으로 만든 글·AI 이미지 확인, 제목 고르기, 서식 그대로 복사, 발행 기록, 주제 창고) |

### 지원사업·교육 행사 자동 수집
1. 기업마당(bizinfo.go.kr) > 정책정보 개방 API 에서 인증키 발급 (지원사업·행사정보 같은 키로 동작)
2. Supabase Edge Function 비밀값에 `BIZINFO_API_KEY` 추가 (행사 키를 따로 받으면 `BIZINFO_EVENT_API_KEY`)
3. `supabase/functions/sync-support-programs` 배포 (Verify JWT 끔)
4. `supabase/migrations/20261114_support_programs.sql`, `20261114_biz_events.sql` 실행 (테이블 + 매일 06시·18시 자동 실행)
5. 처음 한 번은 지난 공고까지 채우기: 함수에 `{"pages": 20}` 로 POST (30분 안 재실행은 무시)
6. 필드 점검: `{"probe": "events"}` 또는 `{"probe": "programs"}` 로 POST 하면 원본 응답 한 건을 돌려줌 (저장 없음)

검색 노출: `/product/:id`·`/biz/:id` 는 `api/page.js` 가 제목·설명·사진을 html 에 미리 채워 내려주고, `/sitemap.xml` 은 `api/sitemap.js` 가 DB 에서 만든다 (Vercel 함수, 로컬 서버에서는 동작하지 않음).

공용: `app.css`(디자인 토큰), `js/app.js`(로그인 상태·탭바·포맷), `js/supabase-client.js`.

## DB
`supabase/migrations/20261002_pandasanda_simple_market.sql` 을 Supabase SQL Editor 에서 한 번 실행하세요.
(9개 카테고리, products 단순화, 찜 수 자동 집계. 그 파일의 chats/messages 는 `20261208_chat_off_product_qna.sql` 로 닫힘)

## 로컬 실행
```bash
python3 dev-server.py   # http://localhost:8743 (vercel.json 의 clean URL 흉내)
```

## 앱 (안드로이드 플레이스토어 · 아이폰 홈 화면에 추가)
- **안드로이드**: `android/` = Trusted Web Activity. 크롬으로 https://www.pandasanda.com 을 주소창 없이 띄우는 앱 (패키지 `com.pandasanda.app`). 사이트를 고치면 앱에도 바로 반영되고, 웹 푸시가 앱 알림으로 옴. 다시 올려야 하는 건 아이콘·이름·주소·권한을 바꿀 때뿐
  - 빌드: GitHub Actions `android` (android/ 가 바뀌면 자동, 또는 Actions 탭 › android › Run workflow). 실행 화면 아래 Artifacts 의 `pandasanda-apk`(휴대폰 설치용), `pandasanda-aab`(플레이 콘솔 업로드용)
  - 서명: 저장소 Settings › Secrets and variables › Actions 에 `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. 없으면 테스트용 APK 만 나오고 주소창이 보일 수 있음. **키 파일(.jks)은 저장소에 절대 넣지 말 것**
  - 사이트와 앱 연결: `/.well-known/assetlinks.json` 에 서명 키 SHA-256. 플레이 콘솔에서 "Play 앱 서명"을 쓰면 콘솔 › 앱 무결성 › 앱 서명 키 인증서의 SHA-256 도 이 파일에 **추가**해야 스토어에서 받은 앱에 주소창이 안 보임
  - 출시 후 `js/app.js` 의 `PS.PLAY_STORE_URL` 을 채우면 안드로이드 크롬 방문자에게 설치 안내가 뜸
- **아이폰**: 앱스토어 없이 Safari "홈 화면에 추가"(PWA). 두 번째 화면부터 14일에 한 번 안내 시트(`PS.installGuide`), 설정 › 앱으로 쓰기. 홈 화면에서 연 판다산다는 웹 푸시도 받음 (iOS 16.4+)
- 측정: `install_hint`(안내 봄), `install_click`(플레이스토어로 이동)

## 유료 서비스 (업체 플랜 · 이용권 · 광고) — 계좌이체 + 팝빌
회사 자신의 서비스 이용요금(업체 플랜·이용권·광고)은 토스페이먼츠가 아니라 회사 통장 계좌이체로 받는다. 회원 간 거래(물건)는 아래 "채팅 종료 · 상품 문의 · 결제하기"의 토스페이먼츠 결제하기로.
`supabase/migrations/20261127_billing.sql` + Edge Function `bank-sync` (Verify JWT 끔) + 화면 `/biz-premium`(업체 플랜), `/admin/billing`(운영자), `/ads`(광고 안내·문의).

| 상품 | 공급가액 (부가세 별도) | 입금액 | 내용 |
|---|---|---|---|
| 프로 1·3·12개월 | 3만 / 9만 / 30만 원 | +10% | 노출 혜택(매일 자동 끌어올리기·동네 업체 맨 앞·추천 물건 4개) + 30일 견적 30건·매입 제안 3건 |
| 비즈 1·3·12개월 | 9만 / 27만 / 90만 원 | +10% | 노출 혜택 + 견적 무제한·매입 제안 10건 |
| 견적권 10장 | 2만 원 | 22,000원 | 플랜 한도를 다 쓴 뒤 견적 1건에 1장 |
| 매입 제안권 3장 | 3만 원 | 33,000원 | 플랜 한도를 다 쓴 뒤 매입 제안 1건에 1장 |
| 광고 | 계약마다 | +10% | 지원사업 목록·상세, 교육·행사 목록, 30초 진단 결과에 '광고' 표시로 1개 |

- **무료**: 견적 30일 3건, 매입 제안 0건. **가입 후 30일은 프로 혜택 무료** (그 기간에 만든 업체는 노출 혜택도 자동)
- 가격 바꾸기: `update billing_products set supply_amount = 35000, list_supply = 35000 where code = 'pro_1';` (화면은 바로 따라감. 이용약관 제17조·`/policy`·`/biz-premium` 안내 문구·`journeys` 문구의 숫자도 같이). 한도는 `plan_limit()` 함수
- 흐름: 업체가 주문 → 화면에 계좌·입금액·입금자명 코드(`PS0000`) → `bank-sync` 가 한국시간 07~23시 10분마다 팝빌로 통장 입금 내역을 가져와 맞춤 → 플랜 기간·이용권 적용 + 웹 푸시 → 전자세금계산서(영수) 자동 발행
- 자동으로 맞추는 기준: ① 입금자명에 코드가 있고 금액이 같음 (기한 지난 지 7일 안 된 주문도) ② 같은 금액으로 기다리는 주문이 하나뿐이고 입금자명이 그 주문의 상호와 같음. 나머지는 `/admin/billing` 의 '확인 필요'에서 주문을 골라 연결
- 환불: `/admin/billing` › 결제·환불 › 환불 처리 → 기준 금액이 미리 채워짐 (약관 제17조 ⑦) → 고객 계좌로 **직접 이체한 뒤** 기록 → 혜택이 줄고 수정세금계산서(전액: 계약의 해제, 일부: 공급가액 변동) 자동 발행. 발행 전 전액 환불이면 계산서를 내지 않음
- 다른 플랜으로 바꾸기는 지금 플랜이 끝난 뒤 (바로 바꾸려면 운영자가 환불 + 새 주문으로)
- 광고: `/admin/billing` › 광고 › 새 광고 만들기 (draft) → 계약 주문 만들기 (광고주 사업자 정보) → 입금 안내가 복사됨 → 입금되면 광고가 자동으로 켜지고 계산서 발행. 기간이 끝나면 자동으로 꺼짐. 정책자금 대행·대출 중개 등은 받지 않음 (`/ads`)

### 처음 설정 (한 번)
1. 마이그레이션 실행 (토스 자동결제 cron 을 끄고, 남은 구독은 해지 처리. 이미 결제한 프리미엄 기간은 그대로)
2. 입금 계좌: `update billing_settings set bank_name = '기업은행', account_no = '000-000000-00-000', account_holder = '베르소이' where id = 1;`
3. 팝빌(popbill.com) 가입 → 연동 신청(LinkID·SecretKey 발급) → 공동인증서 등록(세금계산서) → 계좌조회에 회사 계좌 등록·정액제 신청. 함수 서버는 고정 IP 가 없으니 연동 IP 제한은 끈다
4. Edge Function 비밀값: `POPBILL_LINK_ID`, `POPBILL_SECRET_KEY`, `POPBILL_IS_TEST`(처음엔 `true` = 테스트베드, 운영은 `false`), `POPBILL_CORP_NUM`(우리 사업자번호), `POPBILL_BANK_CODE`(기관코드 4자리: 기업 0003·국민 0004·농협 0011·우리 0020·신한 0088·하나 0081), `POPBILL_BANK_ACCOUNT`(숫자만), `COMPANY_NAME`, `COMPANY_CEO`, `COMPANY_ADDR`, `COMPANY_BIZ_TYPE`(업태), `COMPANY_BIZ_CLASS`(종목), `COMPANY_EMAIL`. 웹 푸시는 채팅 알림과 같은 VAPID 값
5. `supabase functions deploy bank-sync --no-verify-jwt`
6. 확인: 테스트베드 상태에서 `/admin/billing` › 테스트 입금 (주문의 입금액·코드) → 플랜 적용·계산서 발행까지 되는지. 팝빌 키 없이도 테스트 입금으로 주문 처리까지는 됨 (계산서만 '연동 전'으로 남음)
7. 이용약관·개인정보처리방침은 **2026-12-04 시행**으로 적어 두었다. 시행 7일 전에 화면에 알리고, 시행일에 배포(또는 날짜를 실제 배포일 + 7일로 고쳐서)

옛 `biz-billing`(토스 자동결제) 함수는 더 이상 부르지 않는다. 배포된 함수는 `supabase functions delete biz-billing` 으로 지워도 된다.

## 네이버 블로그 글 자동 준비
네이버는 블로그 글쓰기 API 가 없고, 로봇이 로그인해서 올리면 계정 보호조치·저품질 위험이 커서 **글·이미지는 자동으로 만들고, 올리기는 운영자가 붙여 넣고 예약발행**한다.
`supabase/migrations/20261128_blog_drafts.sql` + Edge Function `blog-draft` (Verify JWT 끔) + 화면 `/admin/blog`.

- 발행 요일: **월** 지원사업(그 주 마감·새 공고, 산업·제조 위주) · **수** 중고 구매 체크 / 고장·정비 / 처분·폐업 (돌아가며) · **금** 안전·법규 / 현장 Q&A (번갈아). 중고 시세 글은 쓰지 않음
- cron 이 **매주 토요일 09:00(한국)에 다음 주 월·수·금 글 3편**을 한꺼번에 만든다 (`20261129_blog_weekly.sql`, 멈춘 글 이어 가기는 3시간마다). 주말에 확인하고 예약발행. 준비되면 운영자에게 푸시 → `/admin/blog` 에서 제목 고르기 → **본문 복사**(빨간 굵은 핵심 문장·이미지 포함 서식) → 네이버 글쓰기에 붙여 넣기 → 태그 복사·붙여 넣기 → 예약발행 → 발행 주소 저장
- 글 규칙 (프롬프트 + 코드 검사, 어기면 다시 씀): 제목 5개 후보(훅, 40자 이하) · 본문 첫 줄 훅 · 주제의 답과 핵심이 본문에 정확히 · 핵심 문장 `**…**` → 빨간 굵은 글씨 · 모든 문장 "~해요"체 (합쇼체가 있으면 다시 씀) · 공백 빼고 500자 이상(목표 1,200~2,000자) · AI 이미지 1~2장
- 단계: (안전·법규만) 웹 검색으로 공식 자료 확인 → 글쓰기 → 규칙 검사(최대 3번) → AI 검수(문제 있으면 한 번 고쳐 씀) → 이미지. 단계마다 함수를 새로 불러서 실행 시간 제한을 피함. 멈추면 다음 cron 이 이어 감
- 주제: `blog_topics` (처음 30개 넣어 둠, `/admin/blog` › 주제 창고에서 추가·삭제, 직접 넣은 주제가 먼저). 이야기 게시판에서 댓글 2개 이상 달린 질문은 Q&A 주제로 자동 추가. 다 떨어지면 AI 가 겹치지 않는 새 주제를 정함
- 글 끝 링크에 `utm_source=naver_blog&utm_campaign=blog_<날짜>_<종류>` 가 붙어서 블로그 유입·가입을 따로 셀 수 있음

설정
1. 마이그레이션 실행 (표, `blog-images` 공개 저장소, cron, 처음 주제)
2. Edge Function 비밀값: `ANTHROPIC_API_KEY`(이미 있으면 그대로) + 이미지 키 **하나**: 무료 `CLOUDFLARE_ACCOUNT_ID` + `CLOUDFLARE_API_TOKEN`(Workers AI FLUX.1 schnell, 하루 무료 한도 안, 토큰 권한은 Workers AI 읽기·편집), 또는 유료 `OPENAI_API_KEY`(gpt-image-1, `OPENAI_IMAGE_MODEL` 로 변경) 또는 `GEMINI_API_KEY`(`GEMINI_IMAGE_MODEL`, 기본 gemini-2.5-flash-image). 푸시는 채팅 알림의 VAPID 키를 같이 씀
3. `supabase functions deploy blog-draft --no-verify-jwt`
4. 확인: `/admin/blog` › "다음 발행일 글 지금 만들기" (3~6분 걸림). 함수 실행 시간 제한(무료 150초)에 걸리면 함수 로그에 남고 cron 이 이어 감

## 이야기 게시판 자동 글
`supabase/migrations/20261129_story_auto.sql` + Edge Function `story-auto` (Verify JWT 끔). 글쓴이는 운영자 계정, 본문 첫머리에 `[판다산다 블로그]`·`[이번 주 현장 질문]` 을 붙이고 끝에 "판다산다 운영팀이…" 를 적어 운영자 글임을 밝힘.
- 블로그 요약: 매일 10:30(한국) — 그날 발행일인 블로그 글(준비됨·발행함)을 300~800자 이야기 글로 다시 쓰고 현장 경험을 묻는 질문으로 끝냄. 링크는 1개 (발행 주소를 저장했으면 블로그, 아니면 글 종류에 맞는 판다산다 화면, `utm_source=story`), 블로그 이미지 1장
- 이번 주 현장 질문: 일요일 11:00(한국) — 계절·다음 주 블로그 주제를 참고한 참여형 질문, 이미 올린 질문과 겹치지 않게
- 같은 글은 한 번만 (`story_auto_posts`). 이야기 자동 검토의 "링크 2개 이상 숨김" 규칙에 걸리지 않게 주소는 `pandasanda.com/…` 꼴로 쓰고, 게시판 화면이 판다산다·네이버 블로그 주소만 누를 수 있는 링크로 바꿔 보여 줌
- 미리 보기: 운영자 토큰으로 `{ "weekly": true, "dry_run": true }` (또는 `daily`)

## 채팅 종료 · 상품 문의 · 결제하기 (2026-12, 토스페이먼츠 입점 보완)
토스페이먼츠 심사: ① 회원 간 채팅이 있으면 입점 불가 (관련 문구가 남아도 안 됨) ② 상품은 정찰제, '결제하기' 버튼과 결제창이 보여야 함.
`supabase/migrations/20261208_chat_off_product_qna.sql` + Edge Function `qna-push` (Verify JWT 끔) + `PS.SAFE_PAY = true`.

- **채팅 없앰**: `chat.html`·`chat-push` 함수 삭제, `/chat` → `/qna` 로 넘김. DB 는 chats/messages 를 회원이 읽고 쓰지 못하게 막고(실시간·푸시 트리거·`start_direct_chat` 제거), 남은 기록은 회사만 보관하다가 **2027-06-08** 에 cron(`purge-old-chats`)이 지움 (개인정보처리방침에 적은 날짜). 배포된 `chat-push` 함수는 `supabase functions delete chat-push`
- **상품 문의 (게시판형 Q&A)**: 물건 화면 아래 '상품 문의' 목록 + 문의하기 시트(비밀 문의 가능). 판매자는 같은 화면에서 답변. 문의함 `/qna`, 탭바 '문의' 배지 = 답 안 한 받은 문의 + 안 본 답변
  - 쓰기는 함수로만: `ask_product_question`, `answer_product_question`, `delete_product_question`(답변 전 본인), 읽기 `get_product_questions`(비밀 문의는 가림), `my_product_questions('received'|'sent')`, `qna_badge`, `mark_answers_seen`
  - 전화번호·이메일·링크·카톡/오픈채팅·계좌·직거래·네고/할인 문구는 저장하지 않음 (`qna_text_problem`, 결과 `contact`·`offsite`). 하루 20건
  - 물건의 `inquiry_count` 는 이제 문의 수 (화면 표기 '문의')
  - 운영 숨김: `update product_questions set hidden = true where id = ...;`
- **결제하기**: 정찰제. 물건 화면 버튼 = 찜 · 상품 문의 · 결제하기 (규격·수량 고르고 장바구니 또는 결제하기 → `/checkout` 토스 결제위젯). 가격 0원(예전 '가격 협의') 물건은 '가격 준비 중', 안전결제 판매자가 아니면 '결제 준비 중'으로 비활성. 물건 수정 화면의 '가격 협의'도 없앰
- 배포 순서: SQL 실행 → `supabase functions deploy qna-push --no-verify-jwt` → 사이트 배포. **`PS.TOSS_CLIENT_KEY` 는 지금 토스 문서용 테스트 키** — 계약 후 받은 실제 키(위젯 `live_gck_…`)로, 서버 `TOSS_SECRET_KEY` 도 짝 맞춰 바꿀 것
- 이용약관(제2·8·10·11·13·14조, 제5장 제15조~제15조의4)·개인정보처리방침·`/policy` 는 **2026-12-15 시행**으로 적어 둠 (12-08 공지, 홈 띠 `POLICY_NOTICE`)

## 안전결제 판매자
토스페이먼츠 정책상 비사업자 개인의 판매 대금 정산(C2C)은 안 되므로, 결제하기(카드결제·정산)는 **승인된 사업자 판매자**만 쓸 수 있다.
개인 판매자 물건은 올릴 수 있지만 '결제 준비 중'으로 결제가 열리지 않는다. 조건은 `supabase/migrations/20261112_pay_sellers.sql` 참고 (주문 생성 트리거와 `toss-confirm` 에서도 막음).

- 판매자: `/pay-seller` 에서 사업자 인증 → 통신판매업 신고번호(또는 면제) 신청
- 운영자 승인: `select approve_pay_seller('<profile_id>');` / 반려: `select reject_pay_seller('<profile_id>', '사유');`
- 신청 대기 목록: `select profile_id, company_name, biz_reg_no, mail_order_no, mail_order_exempt, mail_order_cert_path, pay_requested_at from business_verifications where pay_status = 'requested';`

## 신뢰 장치 (거래 후기 · 사기 신고)
`supabase/migrations/20261112_trust.sql`:

- **거래 후기**: 수령 완료된 결제하기 주문의 상대에게 거래마다 한 번 (좋았어요/보통/별로 + 한 줄). 프로필 '받은 후기' 탭, 상품 화면에 요약
- **사기 신고**: 상품·프로필에서. 한 사람이 같은 상대는 한 번, 하루 10건까지. 서로 다른 3명 이상이 신고(기각 제외)하거나 운영자가 확정하면 그 사람의 상품·프로필에 주의 표시
- 운영: `select * from user_reports where status = 'open' order by created_at desc;` → `update user_reports set status = 'confirmed' | 'dismissed' where id = ...;` 부적절한 후기는 `delete from trade_reviews where id = ...;`

## 알림 (웹 푸시)
- **사이트를 열어 둔 동안**: 탭바 '문의' 배지(숫자)·브라우저 탭 제목 `(n)` (화면을 다시 볼 때 새로 고침)
- **사이트를 닫아도**: `sw.js` + `manifest.webmanifest` + `push_subscriptions`(`20261112_chat_push.sql` 에서 만든 표) + Edge Function `qna-push`(상품 문의·답변), `community-push`, `rfq-push`, `journeys` 등
  - 문의함 위 "알림 켜기" 또는 설정 › 이 기기 알림에서 켬. 기기(브라우저)마다 따로
  - 아이폰은 Safari에서 "홈 화면에 추가"한 뒤 홈 화면 앱에서만 켤 수 있음 (iOS 16.4+)
  - 로그아웃하면 그 기기 알림은 꺼짐
  - Edge Function 비밀값: `VAPID_PUBLIC_KEY`(= `js/app.js` 의 `PS.VAPID_PUBLIC_KEY`), `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`

## 마케팅 측정
`supabase/migrations/20261122_marketing_events.sql` 실행 → 사이트 안 행동이 `marketing_events` 에 쌓인다 (쿠키 없음, 로봇 제외, 90일 뒤 자동 삭제).
브라우저에서 `PS.track('이름', { ... })` (`js/supabase-client.js` 의 `psTrack`). 들어온 경로(UTM·외부 사이트·초대 링크)가 모든 기록에 `utm` 으로 붙는다 (새 UTM 링크로 다시 오면 그걸로 바뀜).

| 이벤트 | 언제 |
|---|---|
| `session_start` | 방문 시작 (탭 세션마다 한 번, 들어온 경로) |
| `sign_up` | 가입 (이메일·카카오, 초대 여부) |
| `login_start` | 카카오 로그인 버튼 누름 |
| `home_view`, `home_cta_click` | 홈 보기 / 홈에서 판매·구매·검색·지원사업·물건 누름 (A/B 문구 포함) |
| `product_create` | 물건 등록 |
| `qna_ask`, `qna_answer` | 상품 문의 남김 / 판매자 답변 (예전 `chat_start` 자리) |
| `biz_create` | 업체 소개 처음 등록 |
| `alert_subscribe` | 키워드 알림 / 지원사업 마감 알림 켬 |
| `share` | 공유 (물건·업체·지원사업·이야기·초대) |
| `premium_view`, `billing_order` | 업체 플랜 화면 보기 / 플랜·이용권 주문 (입금 확인은 서버가 `billing_paid`) |
| `ads_view`, `ads_inquiry`, `ad_view`, `ad_click` | 광고 안내 화면 / 광고 문의 / 광고 노출 / 광고 클릭 |
| `install_hint`, `install_click` | 앱으로 쓰기 안내 봄 (아이폰 홈 화면에 추가 / 안드로이드 설치) / 플레이스토어로 이동 |
| `purchase` | 안전결제 완료 |
| `diagnose_view`, `diagnose_complete` | 진단 화면 보기(어디서 왔는지 `from`) / 결과 보기 (고른 답) |
| `diagnose_unlock_click`, `diagnose_saved` | 익명이 "무료로 전체 보기" 누름 / 로그인 후 답 저장 |

진단 답은 `supabase/migrations/20261122_company_profiles.sql` 의 `company_profiles` 에 저장된다 (본인만 읽기). 진단 → 가입 전환: `select * from marketing_funnel(14) where step like 'diagnose%' or step = 'sign_up';`

운영자 확인 (SQL Editor):
- 단계별 사람 수: `select * from marketing_funnel(7);`
- 채널별 가입: `select * from marketing_signups_by_source(30);`

외부 홍보 링크에는 UTM 을 붙인다. 예) `/support?utm_source=naver_blog&utm_medium=content&utm_campaign=weekly_support`

**GA4**: `js/supabase-client.js` 의 `GA4_ID` 에 측정 ID 를 넣으면 같은 이벤트가 GA4 로도 간다. 켜기 전에 개인정보처리방침의 쿠키 항목("광고나 추적을 위한 쿠키를 쓰지 않습니다")과 처리 위탁(Google)을 먼저 고칠 것.

### 홈 문구 A/B 테스트
`index.html` 의 `HERO`. 방문자마다 a(거래 중심) / b(물건 + 지원금) 중 하나로 고정. 2주 정도 쌓은 뒤:
```sql
select v.props->>'variant' as variant,
       count(distinct v.anon_id) as viewers,
       count(distinct c.anon_id) as clickers,
       round(100.0 * count(distinct c.anon_id) / nullif(count(distinct v.anon_id), 0), 1) as click_rate
  from marketing_events v
  left join marketing_events c on c.name = 'home_cta_click' and c.anon_id = v.anon_id and c.props->>'variant' = v.props->>'variant'
 where v.name = 'home_view' and v.created_at > now() - interval '14 days'
 group by 1;
```
이긴 문구를 html 의 h1 으로 옮기고 테스트를 끝낸다.

## 카카오 로그인
1. Kakao Developers > 내 애플리케이션(지도에 쓰는 앱) > 카카오 로그인 활성화, Redirect URI 에 Supabase 콜백 주소(`<프로젝트 주소>/auth/v1/callback`) 추가
2. 동의항목: 닉네임(필수), 프로필 사진(선택). 이메일은 비즈 앱 전환 후에만 받을 수 있으니, 전이라면 Supabase 에서 "Allow users without an email" 을 켠다
3. 앱 키 > REST API 키 = Client ID, 보안 > Client Secret 발급·활성화 → Supabase > Authentication > Sign In / Providers > Kakao 에 넣고 켬
4. Supabase > Authentication > URL Configuration 의 Redirect URLs 에 사이트의 `/login**` 주소 추가
5. `js/app.js` 의 `PS.KAKAO_LOGIN = true` 로 바꾸면 로그인 화면에 노란 버튼이 나타난다

## 행동별 자동 메시지 (웹 푸시 + 이메일)
`supabase/migrations/20261122_journeys.sql` + Edge Function `journeys` (Verify JWT 끔). 매일 한국시간 10:30 에 cron 이 한 번 돌린다.

| 메시지 | 받는 사람 | 종류 | 채널 |
|---|---|---|---|
| `consent_reconfirm` | 광고 수신 동의 후 23개월 (2년 재확인, 정보통신망법 제50조 제8항) | 법정 안내 | 푸시·이메일 |
| `premium_expiring` | 플랜·첫 달 무료·초대 보상이 3일 안에 끝나는데 연장 주문 없음 | 정보성 | 푸시·이메일 |
| `product_stale_7` | 물건 올린 지 7일, 문의 0건 | 정보성 | 푸시·이메일 |
| `product_stale_3` | 물건 올린 지 3일, 문의 0건 | 정보성 | 푸시 |
| `welcome_diagnose` | 가입 다음 날, 진단·마감 알림 안 함 | 정보성 | 푸시·이메일 |
| `biz_weekly` | 업체 주인, 월요일 (지난주 조회수) | 정보성 | 푸시·이메일 |
| `biz_upsell` | 플랜 없는 업체 조회 30회 이상, 30일에 한 번 | **광고성** | 동의한 채널만 |
| `dormant_30` | 마지막 방문 30~37일 전 (그동안 새 지원사업 수) | **광고성** | 동의한 채널만 |

규칙
- 위 표 순서가 우선순위. 한 사람에게 **하루 1통, 7일 3통**까지 (법정 안내는 제외). 같은 메시지(사람·종류·대상)는 한 번만
- 광고성: `marketing_consents` 에서 동의한 채널로만, 제목 앞 `(광고)`, 이메일 아래에 전송자 정보와 수신거부 링크
- 실제 발송은 08~21시에만 (누가 다른 시각에 불러도 거절). 정보성 이메일도 설정이나 메일의 링크에서 끌 수 있음
- 동의: 가입 화면 `(선택)` 체크박스(기본 꺼짐) 또는 설정 › 알림 받기. 바꾸면 날짜와 처리 결과를 화면에 알림
- 수신거부 링크: `/unsubscribe?t=토큰` (로그인 없이). 토큰은 방문 기록에 남기지 않음

설정
1. 마이그레이션 실행, `supabase functions deploy journeys --no-verify-jwt`
2. 이메일(선택): resend.com 가입 → 도메인(pandasanda.com) 인증 → Edge Function 비밀값 `RESEND_API_KEY`, `EMAIL_FROM`(예: `판다산다 <noreply@pandasanda.com>`). 없으면 푸시만 나감
3. 웹 푸시는 상품 문의 알림과 같은 VAPID 비밀값을 씀

운영
- 미리보기 (보내지 않음, 운영자 키 필요):
  `curl -X POST <함수 주소>/journeys -H "Authorization: Bearer <service_role 키>" -d '{"dry_run":true}'` · 하나만: `{"dry_run":true,"only":"biz_weekly"}`
- 메시지별 성과 (보냄 → 눌러서 들어옴):
```sql
select s.props->>'journey' as journey, count(*) as sent,
       count(distinct c.profile_id) as clicked,
       round(100.0 * count(distinct c.profile_id) / nullif(count(*), 0), 1) as click_rate
  from marketing_events s
  left join marketing_events c on c.name = 'journey_click' and c.profile_id = s.profile_id
   and c.props->>'journey' = s.props->>'journey' and c.created_at between s.created_at and s.created_at + interval '3 days'
 where s.name = 'journey_sent' and s.created_at > now() - interval '30 days'
 group by 1 order by 2 desc;
```
- 문구는 `supabase/functions/journeys/index.ts` 의 `JOURNEYS`, 대상 조건은 마이그레이션의 `journey_candidates`
- 카카오 알림톡을 붙일 때는 `JOURNEYS` 에 채널을 하나 더 두고 정보성 메시지만 알림톡으로 (광고는 친구톡·브랜드 메시지)

## 검색 유입 자동 페이지 (시세 · 지역 매물 · 주간 지원사업)
`api/seo.js` 가 서버에서 다 그려 내려준다 (Vercel 함수, 로컬 서버에서는 동작하지 않음). 30분 캐시.
- **매물이 3개보다 적은 페이지는 `noindex`**, 사이트맵에도 넣지 않음 (빈 페이지로 검색 품질 점수가 깎이지 않게). 매물이 늘면 자동으로 사이트맵에 들어감
- 시세 품목은 `api/seo.js` 의 `ITEMS` (주소 이름 → 제목에서 찾을 말). 같은 목록이 `js/app.js` 의 `PS.PRICE_ITEMS`(상품 화면 "○○ 시세 보기" 링크)와 `price.html` 칩에 있으니 바꿀 때 같이
- 시세는 판매자가 올린 가격 기준이고, 화면에도 그렇게 적혀 있음 (실거래가 아님)
- 상품 화면 아래 "○○ 시세 보기 · ○○구 매물 더 보기" 링크로 이어짐
- 방문은 `seo_view` 이벤트로 기록 (`kind`: price / area / cat / weekly)

### 인스타그램·스레드 자동 발행 (매주 월요일 10:00, 여러 장 슬라이드)
- 목표: 지원사업으로 눈길 → 매물 구경 → 판매자 모집 → 가입. 슬라이드: 표지 훅 · 지원금 TOP3 · 새 지원사업 · (구해요·처분 요청이 있으면) 찾는 사람 · 판다산다 픽(매주 다른 매물 4개) · 판매자 모집 · 가입 혜택
- 표지 문구 4종이 주마다 돌아감 (마감 N건 / 새 공고 N건 / 안 쓰는 장비 돈이 됩니다 / TOP3). 농업·어업·음식점 공고는 강조 자리에서 뺌 (`api/_social.js` 의 `OFF`)
- 주소: `/social/weekly.json`(슬라이드 목록·캡션), `/social/weekly/1.jpg …` (`api/social.js` → `api/_social.js`, 판다 스티커 `이미지/stickers`)
- 예전 한 장 카드 `/support/weekly.jpg` 는 그대로 둠
- 발행: Edge Function `social-publish` (Verify JWT 끔) + `supabase/migrations/20261123_social_publish.sql` (토큰·발행 기록 표, 월요일 cron)
- 같은 주·같은 곳은 한 번만 (`social_posts`), 실패한 주는 다음 호출 때 다시. 토큰은 30일마다 자동 갱신(`social_accounts`)
- 비밀값: `INSTAGRAM_ACCESS_TOKEN`(인스타그램 로그인 방식 장기 토큰, 프로페셔널 계정 + `instagram_business_content_publish`), `THREADS_ACCESS_TOKEN`(스레드 장기 토큰 + `threads_content_publish`). 있는 쪽만 올림
- 미리보기(운영자): `curl -X POST <함수 주소>/social-publish -H "Authorization: Bearer <service_role 키>" -d '{"dry_run":true}'` → 이미지 주소·캡션
- 지금 바로 올리기(운영자): `-d '{"run":true,"force":true,"only":"threads"}'`
- 결과: `select platform, week, status, media_id, error from social_posts order by week desc;`

### 매주 월요일 할 일 (5분)
1. `/weekly-card` 열기 → **카드 이미지 저장**
2. 네이버 블로그: 이미지 + "블로그용 복사" 글 / 카페: "카페용 복사" / 카카오톡 채널: 이미지 + "카톡 채널용 복사"
3. 링크에 `utm_source=naver_blog|naver_cafe|kakao_channel`, `utm_campaign=weekly_<월요일 날짜>` 가 붙어 있어 채널별 가입은 `select * from marketing_signups_by_source(30);` 로 확인

## 구해요 (견적 요청)
`rfq.html` (`/rfq` 목록 · `/rfq/new` 올리기 · `/rfq/:id` 상세 · `/rfq?mine=1` 내 요청·보낸 견적) + `supabase/migrations/20261122_rfq.sql` + Edge Function `rfq-push` (Verify JWT 끔).

- 구매자: 찾는 물건을 올림 (14일 열림, 동시에 5건·하루 10건까지, 제목·내용에 전화번호 쓰면 막음)
- 업체(운영 중인 업체 소개가 있는 사람): 견적 1건씩. **30일 기준 무료 3건 · 프로 30건 · 비즈 무제한**, 다 쓰면 견적권 1장씩 → 그것도 없으면 플랜·이용권 안내 (아래 "유료 서비스")
- 구매자 정보는 공개되지 않음. 견적은 구매자와 낸 업체만 보고, 마음에 들면 **구매자가 업체 화면(전화하기)으로 연락** (회원 간 채팅은 없음)
- 알림: 새 요청 → 같은 분류·지역 업체 주인 30명까지(같은 분류+지역 → 같은 분류 → 같은 지역 순), 새 견적 → 구매자. 웹 푸시
- 들어오는 곳: 홈 띠, 산다에서 검색 결과가 없을 때 "'○○' 구해요 올리고 견적 받기", 마이 › 구해요·받은 견적, 업체 소개 관리
- 쓰기는 모두 함수(`create_rfq`, `submit_quote`, `close_rfq`)로만, 읽기는 `rfq_view`·`my_rfqs`
- 측정: `rfq_create`, `rfq_quote`, `rfq_contact`(업체 보고 연락하기 누름, 예전 `rfq_chat`), `rfq_close`, `rfq_quota_full`(한도·이용권 다 씀 → 플랜 안내 봄), `rfq_cta`, 서버 `rfq_notified`

운영 확인:
```sql
-- 요청별 알린 업체 수·견적 수 (최근 30일)
select title, category, region, notified_count, quote_count, status, created_at from rfq_requests where created_at > now() - interval '30 days' order by created_at desc;
-- 견적 0건 요청 비율 (업체가 부족한 분류·지역 찾기)
select category, count(*) as requests, count(*) filter (where quote_count = 0) as no_quote from rfq_requests group by 1 order by 2 desc;
```
설정: 마이그레이션 실행 → `supabase functions deploy rfq-push --no-verify-jwt`

### 설비 일괄 처분 (처분해요)
구해요를 뒤집은 것: 공장이 설비 목록·사진(10장)·처분 사유·희망 시기를 올리면 매입 업체가 **매입 제안가**를 보냄. 같은 표(`rfq_requests.kind = 'sell'`)·견적·알림을 씀. 매입 제안 한도는 따로: **30일 기준 무료 0건 · 프로 3건 · 비즈 10건**, 그 밖에는 매입 제안권 1장씩. 30일 동안 열림.
- 화면: `/rfq?k=sell`(목록 탭), `/rfq/new?kind=sell`(올리기), 상세는 같은 `/rfq/:id`. 안내 페이지 `/liquidation`(검색 유입용, FAQ 구조화 데이터)
- 들어오는 곳: 판다(물건 올리기) 첫 화면 "공장 정리·이전으로 설비가 많나요?", 마이 › 구해요·처분, 구해요 목록 탭
- SQL: `supabase/migrations/20261123_rfq_sell.sql` (열 추가 + `create_rfq`·`rfq_view`·`my_rfqs` 확장, 예전 호출도 그대로 동작). **SQL 실행 → `rfq-push` 다시 배포 → 사이트 배포** 순서
- 측정: `liquidation_view`, `rfq_create`(kind=sell, reason, photos), `rfq_cta`(from=liquidation_*)
