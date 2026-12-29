/* ============================================================
   全站 Supabase 连接配置
   ------------------------------------------------------------
   如果某些电脑能打开本站却连不上 Supabase，通常是 supabase.co
   被网络拦截或 DNS 污染。配置一个反向代理域名后，全站自动改走
   该域名；留空则继续直连官方域名。

   反代需要同时转发：
     /rest/v1/     数据库
     /auth/v1/     登录鉴权
     /storage/v1/  图片库
     /realtime/v1/ 私信实时（需要 WebSocket 升级）
     /functions/v1/ AI 助手
   ============================================================ */
(function () {
    var OFFICIAL_URL = "https://qaqaeijbozwtlvxgckaz.supabase.co";
    var PROXY_URL = ""; // 填你的反代域名，例如：https://api.example.com

    window.Q_SUPABASE_URL = (PROXY_URL || OFFICIAL_URL).replace(/\/+$/, "");
    window.Q_SUPABASE_ANON_KEY = "sb_publishable_rzCtAhhsB6--u_0U0lNE4w_BgDGUApS";
})();
