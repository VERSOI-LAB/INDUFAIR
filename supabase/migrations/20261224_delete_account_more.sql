-- 회원 탈퇴(delete-account)가 지원사업 진단 정보와 마감 알림 설정도 지울 수 있게 서버 권한 추가
grant select, delete on public.company_profiles, public.support_alerts to service_role;
