-- '수령 완료'를 '구매 확정'으로 (2026-12-13)
--   구매 확정 전: 발송 뒤에도 구매자는 request_order_cancel 로 '취소·반품 요청' → 판매자 동의 시 order-cancel 로 전액 환불
--   구매 확정(confirm_order_received) 뒤: 요청 불가(request_order_cancel 이 'received' 반환), 정산 시작
--   확정을 안 누르면 발송 후 14일에 자동 확정(auto_confirm_orders, 변경 없음)
--   그래서 수령 뒤 따로 받던 반품 요청(20261213_order_flow_return)은 없앰. 컬럼은 기록용으로 남김
drop function if exists public.request_order_return(uuid, text);
drop function if exists public.reject_order_return(uuid);
