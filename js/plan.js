// 판다산다 유료 서비스(사업자 구독·견적권) 공통: 장바구니와 카드 등록. biz-premium, plan-cart, plan-order 에서 씀
(function () {
  var KEY = 'ps_plan_cart';
  var isPlan = function (c) { return /^pro_/.test(c); };
  var PLAN = window.PLAN = {
    money: function (n) { return Number(n || 0).toLocaleString('ko-KR') + '원'; },
    vat: function (n) { return Math.floor(n / 10); },
    total: function (n) { return n + Math.floor(n / 10); },
    day: function (v) { var d = new Date(v); return d.getFullYear() + '.' + (d.getMonth() + 1) + '.' + d.getDate(); },
    // 장바구니: 상품 코드 목록. 구독은 기간을 하나만 담음
    items: function () {
      try { var a = JSON.parse(localStorage.getItem(KEY) || '[]'); return Array.isArray(a) ? a.filter(function (x) { return typeof x === 'string'; }) : []; } catch (e) { return []; }
    },
    save: function (a) { try { localStorage.setItem(KEY, JSON.stringify(a)); } catch (e) {} },
    add: function (code) {
      PLAN.save(PLAN.items().filter(function (c) { return c !== code && !(isPlan(c) && isPlan(code)); }).concat(code));
    },
    remove: function (code) { PLAN.save(PLAN.items().filter(function (c) { return c !== code; })); },
    // 카드 정기결제 키. 비면 계좌이체만, test 면 심사용, live 면 구독은 카드만
    card: function (settings) {
      var k = (settings && settings.toss_client_key) || '';
      if (!/^(test|live)_ck_/.test(k)) k = '';
      return { key: k, live: /^live_/.test(k) };
    },
    // 첫 결제일: 무료 기간·구독이 남았으면 그 끝, 처음이면 30일 뒤(최소 seller_plan_from), 다 썼으면 null(바로)
    firstCharge: function (me, settings) {
      var ends = [me.trial_until, me.paid_until].filter(Boolean).map(Date.parse);
      if (ends.length) return new Date(Math.max.apply(null, ends));
      if (!me.trial_used) return new Date(Math.max(Date.now() + 30 * 86400000, Date.parse((settings && settings.seller_plan_from) || 0) || 0));
      return null;
    },
    agreeText: function (at, amount) {
      return (at ? '<b>' + PLAN.day(at) + '까지 무료</b>이고, 그날부터 매달 <b>' + PLAN.money(amount) + '</b>(부가세 포함)이 등록한 카드로 자동 결제되는 것에 동의해요.'
        : '오늘 <b>' + PLAN.money(amount) + '</b>(부가세 포함)이 결제되고, 매달 등록한 카드로 자동 결제되는 것에 동의해요.') + ' 구독 화면에서 언제든 해지할 수 있어요.';
    },
    // 토스 카드 등록 창. 끝나면 /biz-premium 으로 돌아와 등록을 마침
    openCard: async function (key) {
      if (!window.TossPayments) await new Promise(function (ok, no) {
        var s = document.createElement('script'); s.src = 'https://js.tosspayments.com/v2/standard'; s.onload = ok; s.onerror = no; document.head.appendChild(s);
      });
      try {
        await window.TossPayments(key).payment({ customerKey: PS.user.id }).requestBillingAuth({
          method: 'CARD', successUrl: location.origin + '/biz-premium', failUrl: location.origin + '/biz-premium?cardfail=1',
          customerEmail: PS.user.email || undefined, customerName: (PS.profile && PS.profile.name) || undefined
        });
      } catch (e) { if (!e || e.code !== 'USER_CANCEL') throw e; }
    }
  };
})();
