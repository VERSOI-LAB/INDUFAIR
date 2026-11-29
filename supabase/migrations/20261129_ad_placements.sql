-- 광고 자리 추가: 제조사·유통사 신제품·장비 광고가 실제로 사고파는 사람에게 보이게
--   home(홈 '방금 올라온 물건' 위) · buy_list(산다 목록 위) · product_detail(물건 상세 아래 추천 위) · rfq_list(구해요 목록 아래)
--   기존 지원사업·교육 행사·30초 진단 자리는 그대로. 여러 번 실행해도 안전
alter table public.ad_campaigns drop constraint if exists ad_campaigns_placement_check;
alter table public.ad_campaigns add constraint ad_campaigns_placement_check
  check (placement in ('home', 'buy_list', 'product_detail', 'rfq_list', 'support_list', 'support_detail', 'events', 'diagnose'));
