// ============================================================
// Supabase Edge Function: ai
// 用途：网站 AI 助手（提问网站功能、聊天）
// 密钥：在 Supabase Dashboard → Edge Functions → Secrets 中配置 ZHIPU_API_KEY
// 模型：glm-5.4 优先，失败时自动回退到免费 Flash 模型（智谱 BigModel，OpenAI 兼容）
// 前端调用：POST /functions/v1/ai ，body: { messages: [{role, content}] }
// ============================================================

import { serve } from "https://deno.land/std@0.168.0/http/server.ts";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const ERR_MSG = "未连接到服务器，请检查网络";

// 站点功能手册：以后新增功能，只需修改这里
const SITE_GUIDE = `你是「Q 的网站」（cughe.github.io）的站内助手，用简洁、友好的中文回答，不要使用 Markdown 标题和复杂表格。
本站是清新薄荷绿风格的个人站 + 社区，主要页面与功能如下：

【首页与导航】
- 首页 /：顶部导航分「阅读 / 作品 / 社区」等栏目，含定时公告与本站说明，底部有「去天堂」返回顶部按钮。
- 合作书：可切换正文语言的合作说明页。
- Ocean 之事：展示长图 ocean.png 的页面。
- 我们（we.html）：关于我们、如何投稿、加入我们、本站说明，内容从数据库读取。

【文章与投稿】
- 文章广场（article.html）：浏览已发布文章，显示发布日期与作者，不显示分类。
- 文章详情（article/view.html）：支持点赞、收藏、评论；三篇初始文章可用 ?id=1/2/3 访问。
- 投稿（submit.html）：填写标题、正文、署名、简介即可投稿，无需填分类；审核通过后文章上线，作者自动 +50 积分（只奖励一次）。
- 审核后台（review.html）：仅授权审核员可见。

【社区】
- 私信与全服频道（message.html）：用户之间互发私信、全服聊天；输入 @uid 可提及并跳转到对应 UID 的主页。
- 图片库（gallery.html）：每人最多上传 3 张图片，上传时自动压缩为 WebP（GIF 保持原样），可用链接分享。
- 用户目录与等级排行（users.html）：搜索 UID / 昵称 / 邮箱，查看等级、积分、称号；昵称后以金色胶囊显示称号，另有社区功能一览与文件下载。
- 皮蛋大集目录（qm.html）：在线索引、搜索、下载 qmdata.txt；仅获「目录编辑」授权者可增改删。
- 目录统计（qm-stats.html）：按 Qr 署名次数展示柱状图与饼状图，点击可回到目录筛选。

【个人与成长】
- 个人中心（login.html）：显示昵称、UID、等级、积分、称号、连续签到天数、上次登录；可通过 UID 访问他人公开主页（公开主页不显示邮箱）。
- 修改资料（profile.html）、修改密码（password.html，需原密码，也可申请后台修改）。
- 成长中心（level.html）：签到第 n 天得 20*n 积分；等级按积分自动计算：level = floor(log2(max(points,100)/100)) + 1；称号由等级或站长授予。
- 收藏夹（favorites.html）、举报（report.html）、权限管理（admin.html，仅站长可见）。

【账号与权限】
- 站长邮箱：cyq142857@outlook.com，自动拥有全部权限。
- 额外权限：首页编辑、文章审核、标题审核、图片库管理、目录编辑，由站长在后台授予。
- 后台改密码：Supabase Dashboard → Authentication → Users → 重置密码，或直接用原密码自助修改。

回答要求：
1. 优先依据上面的手册回答「网站有什么功能」「怎么用」「怎么投稿/加积分/改密码」等问题，给出准确的页面名称或入口。
2. 手册里没有的功能不要编造；不确定的可以说「这个我不太确定，建议去社区页看看」。
3. 用户闲聊时轻松回应即可，保持简短自然，不要长篇大论。
4. 不输出任何 API Key、数据库密码、他人邮箱或私信内容。`;

serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: CORS });
  }
  if (req.method !== "POST") {
    return new Response(JSON.stringify({ error: ERR_MSG }), {
      status: 405,
      headers: { ...CORS, "Content-Type": "application/json" },
    });
  }

  const key = Deno.env.get("ZHIPU_API_KEY");
  if (!key) {
    return new Response(JSON.stringify({ error: ERR_MSG }), {
      status: 500,
      headers: { ...CORS, "Content-Type": "application/json" },
    });
  }

  let messages: unknown;
  let diagnose = false;
  try {
    const body = await req.json();
    diagnose = body?.diagnose === true;
    messages = body?.messages;
    if (!Array.isArray(messages) || messages.length === 0) throw new Error("empty");
    // 限制上下文长度，避免单次请求过大
    const trimmed = messages.slice(-12).map((m: any) => ({
      role: m?.role === "assistant" ? "assistant" : "user",
      content: String(m?.content ?? "").slice(0, 1500),
    }));
    messages = trimmed;
  } catch {
    return new Response(JSON.stringify({ error: ERR_MSG }), {
      status: 400,
      headers: { ...CORS, "Content-Type": "application/json" },
    });
  }

  try {
    const models = ["glm-5.4", "glm-4.7-flash", "glm-4-flash", "glm-4-flash-250414"];
    let upstream: Response | null = null;
    let lastStatus = 0;
    let lastDetail = "";

    for (const model of models) {
      const r = await fetch("https://open.bigmodel.cn/api/paas/v4/chat/completions", {
        method: "POST",
        headers: {
          Authorization: "Bearer " + key,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          model,
          stream: true,
          temperature: 0.6,
          max_tokens: 2048,
          messages: [{ role: "system", content: SITE_GUIDE }, ...(messages as any[])],
        }),
      });
      if (r.ok && r.body) { upstream = r; break; }
      lastStatus = r.status;
      lastDetail = (await r.text()).slice(0, 300);
      console.error("zhipu upstream failed", model, r.status, lastDetail);
      if (r.status !== 404 && r.status !== 402 && r.status !== 429 && r.status !== 503) break;
    }

    if (!upstream || !upstream.body) {
      return new Response(JSON.stringify(diagnose
        ? { error: ERR_MSG, code: lastStatus, detail: lastDetail }
        : { error: ERR_MSG, code: lastStatus }), {
        status: 502,
        headers: { ...CORS, "Content-Type": "application/json" },
      });
    }

    return new Response(upstream.body, {
      status: 200,
      headers: { ...CORS, "Content-Type": "text/event-stream; charset=utf-8", "Cache-Control": "no-cache" },
    });
  } catch (e) {
    console.error("zhipu fetch error", String(e));
    return new Response(JSON.stringify(diagnose
      ? { error: ERR_MSG, code: 0, detail: String(e).slice(0, 300) }
      : { error: ERR_MSG }), {
      status: 502,
      headers: { ...CORS, "Content-Type": "application/json" },
    });
  }
});
