-- 상품 이름: 사업자 구독 → 멤버십 (코드·가격은 그대로, 이미 한 주문의 이름은 바꾸지 않음)
update public.billing_products set name = replace(name, '사업자 구독', '멤버십') where tier = 'pro' and name like '사업자 구독%';
