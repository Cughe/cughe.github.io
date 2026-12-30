// ============================================================
// Supabase Edge Function: ai
// 用途：网站 AI 助手（功能问答 + 只读数据库查询 + 登录者本人数据）
// 密钥：Supabase Dashboard → Edge Functions → Secrets 中配置 ZHIPU_API_KEY
// 模型：glm-5.4 优先，失败时自动回退到免费 Flash 模型（智谱 BigModel，OpenAI 兼容）
// 前端调用：POST /functions/v1/ai
//   body: { messages: [{role, content}] }
//   headers: apikey / Authorization: Bearer <anon key>，
//            可选 X-User-Access-Token: <已登录用户的 access_token>
// 安全：模型只能调用白名单只读工具；查询一律走 PostgREST + RLS，
//       不暴露 service_role、auth.users、邮箱、私信正文或任何写操作。
// ============================================================

import { serve } from "https://deno.land/std@0.168.0/http/server.ts";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-user-access-token",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const ERR_MSG = "未连接到服务器，请检查网络";
const DEFAULT_URL = "https://qaqaeijbozwtlvxgckaz.supabase.co";
const MODELS = ["glm-5.4", "glm-4.7-flash", "glm-4-flash", "glm-4-flash-250414"];
const ZHIPU_URL = "https://open.bigmodel.cn/api/paas/v4/chat/completions";

// 站点功能手册：以后新增功能，只需修改这里
const SITE_GUIDE = `你是「Q 的网站」（cughe.github.io）的站内助手，用简洁、友好的中文回答，可用列表和加粗排版，不要用多级大标题或超宽表格。
本站是清新薄荷绿风格的个人站 + 社区，主要页面与功能如下：

【首页与导航】
- 首页 /：Logo 下方有「问 AI」输入框；顶部导航分「阅读 / 作品 / 社区」等栏目，含定时公告与本站说明，底部有「去天堂」返回顶部按钮。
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
- AI 助手（ai.html）：即当前页面。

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
1. 手册里没有的功能不要编造；不确定的可以说「这个我不太确定，建议去社区页看看」。
2. 涉及实时数据（公告、文章、目录、排行榜、自己的积分与未读私信等）时，优先调用提供的只读工具查询，再依据结果回答，并注明是查询到的当前数据。
3. 工具返回「请先登录」时，友好提示用户登录后再问；不要猜测用户的个人信息。
4. 用户闲聊时轻松回应即可，保持简短自然。
5. 不输出任何 API Key、数据库密钥、他人邮箱或私信内容。`;

const TOOLS = [
  {
    type: "function",
    function: {
      name: "get_announcements",
      description: "获取当前正在生效的首页公告（未开始或已结束的不返回）",
      parameters: { type: "object", properties: {}, additionalProperties: false },
    },
  },
  {
    type: "function",
    function: {
      name: "get_page",
      description: "读取本站说明、关于我们、加入我们或如何投稿的正文内容",
      parameters: {
        type: "object",
        properties: {
          key: { type: "string", enum: ["intro", "about", "join", "howto"], description: "页面 key" },
        },
        required: ["key"],
        additionalProperties: false,
      },
    },
  },
  {
    type: "function",
    function: {
      name: "get_articles",
      description: "获取已审核发布的投稿文章列表（标题、作者、发布日期）",
      parameters: {
        type: "object",
        properties: {
          limit: { type: "integer", description: "返回条数，1-10，默认 5" },
        },
        additionalProperties: false,
      },
    },
  },
  {
    type: "function",
    function: {
      name: "get_qm_stats",
      description: "获取皮蛋大集目录的条目总数、Qr 数量、署名次数及署名最多的 Qr",
      parameters: { type: "object", properties: {}, additionalProperties: false },
    },
  },
  {
    type: "function",
    function: {
      name: "search_qm",
      description: "在皮蛋大集目录中按关键词搜索作品标题、作者或备注",
      parameters: {
        type: "object",
        properties: {
          keyword: { type: "string", description: "搜索关键词" },
          limit: { type: "integer", description: "返回条数，1-10，默认 5" },
        },
        required: ["keyword"],
        additionalProperties: false,
      },
    },
  },
  {
    type: "function",
    function: {
      name: "get_leaderboard",
      description: "获取等级积分排行榜前若干名（仅 UID、昵称、积分、称号）",
      parameters: {
        type: "object",
        properties: {
          limit: { type: "integer", description: "返回条数，1-10，默认 5" },
        },
        additionalProperties: false,
      },
    },
  },
  {
    type: "function",
    function: {
      name: "get_my_profile",
      description: "查询当前登录用户自己的 UID、昵称、积分、连续签到天数与称号（需登录）",
      parameters: { type: "object", properties: {}, additionalProperties: false },
    },
  },
  {
    type: "function",
    function: {
      name: "get_my_favorites",
      description: "查询当前登录用户自己收藏的文章列表（需登录）",
      parameters: {
        type: "object",
        properties: {
          limit: { type: "integer", description: "返回条数，1-20，默认 10" },
        },
        additionalProperties: false,
      },
    },
  },
  {
    type: "function",
    function: {
      name: "get_my_unread_messages",
      description: "查询当前登录用户自己的未读私信数量，不返回消息正文（需登录）",
      parameters: { type: "object", properties: {}, additionalProperties: false },
    },
  },
];

function clampLimit(v, def, max) {
  const n = Number(v);
  if (!Number.isFinite(n)) return def;
  return Math.max(1, Math.min(max, Math.floor(n)));
}

function compact(obj) {
  return JSON.stringify(obj).slice(0, 6000);
}

async function fetchJson(url, token, anonKey, init) {
  const headers = {
    apikey: anonKey,
    Authorization: "Bearer " + token,
    Accept: "application/json",
    ...((init && init.headers) || {}),
  };
  const r = await fetch(url, { ...(init || {}), headers });
  if (!r.ok) throw new Error("db " + r.status);
  return { data: await r.json(), headers: r.headers };
}

async function rpcCall(baseUrl, name, params, token, anonKey) {
  const res = await fetchJson(baseUrl + "/rest/v1/rpc/" + name, token, anonKey, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(params || {}),
  });
  return res.data;
}

function builtinTitle(postId) {
  const id = String(postId || "");
  if (id.indexOf("static:") === 0) return "内置文章 #" + id.slice(7) + "（/article/view?id=" + id.slice(7) + "）";
  return "文章 " + id + "（/article/view?id=" + encodeURIComponent(id) + "）";
}

async function runTool(name, args, ctx) {
  const { baseUrl, anonKey, userToken, userId } = ctx;
  const a = args && typeof args === "object" ? args : {};
  const url = baseUrl.replace(/\/+$/, "");

  if (name === "get_announcements") {
    const data = await fetchJson(url + "/rest/v1/announcements?select=content,starts_at,ends_at&order=starts_at.desc&limit=30", anonKey, anonKey);
    const now = Date.now();
    const rows = (Array.isArray(data.data) ? data.data : []).filter(x => {
      const s = x.starts_at ? new Date(x.starts_at).getTime() : 0;
      const e = x.ends_at ? new Date(x.ends_at).getTime() : Infinity;
      return s <= now && e >= now;
    }).slice(0, 10).map(x => ({ content: x.content, starts_at: x.starts_at, ends_at: x.ends_at }));
    return compact({ items: rows, count: rows.length });
  }

  if (name === "get_page") {
    const key = String(a.key || "intro");
    if (!["intro", "about", "join", "howto"].includes(key)) return JSON.stringify({ error: "页面 key 不合法" });
    const data = await rpcCall(url, "get_page", { p_key: key }, anonKey, anonKey);
    const content = Array.isArray(data) && data[0] ? String(data[0].content || "") : "";
    return compact({ key, content: content.slice(0, 3500) || "（该页面暂无内容）" });
  }

  if (name === "get_articles") {
    const lim = clampLimit(a.limit, 5, 10);
    const data = await fetchJson(url + "/rest/v1/submissions?select=id,title,author_name,created_at&status=eq.approved&order=created_at.desc&limit=" + lim, anonKey, anonKey);
    const items = (Array.isArray(data.data) ? data.data : []).map(x => ({
      title: x.title, author: x.author_name || "匿名", date: x.created_at,
      url: "/article/view?id=" + encodeURIComponent(x.id),
    }));
    return compact({ items, note: "另有 3 篇内置示例文章：/article/view?id=1、2、3" });
  }

  if (name === "get_qm_stats" || name === "search_qm") {
    const data = await fetchJson(url + "/rest/v1/qm_entries?select=qmid,title,authors,remark", anonKey, anonKey);
    const rows = Array.isArray(data.data) ? data.data : [];
    if (name === "get_qm_stats") {
      const map = new Map();
      let signs = 0;
      rows.forEach(r => (Array.isArray(r.authors) ? r.authors : []).forEach(au => {
        map.set(au, (map.get(au) || 0) + 1);
        signs++;
      }));
      const top = [...map.entries()].sort((x, y) => y[1] - x[1] || String(x[0]).localeCompare(String(y[0]), "zh-CN")).slice(0, 10);
      return compact({ total_entries: rows.length, qr_count: map.size, total_signatures: signs, top_qr: top });
    }
    const kw = String(a.keyword || "").trim().toLowerCase();
    if (!kw) return JSON.stringify({ items: [], note: "关键词为空" });
    const lim = clampLimit(a.limit, 5, 10);
    const items = rows.filter(r => {
      const hay = [r.title, r.remark, ...(Array.isArray(r.authors) ? r.authors : [])].join(" ").toLowerCase();
      return hay.includes(kw);
    }).slice(0, lim).map(r => ({ qmid: r.qmid, title: r.title, authors: r.authors, remark: r.remark }));
    return compact({ keyword: a.keyword, count: items.length, items });
  }

  if (name === "get_leaderboard") {
    const lim = clampLimit(a.limit, 5, 10);
    const data = await rpcCall(url, "public_user_directory", {}, anonKey, anonKey);
    const items = (Array.isArray(data) ? data : [])
      .sort((x, y) => (Number(y.points) || 0) - (Number(x.points) || 0))
      .slice(0, lim)
      .map(x => ({ uid: x.uid, nickname: x.nickname, points: x.points, title: x.title }));
    return compact({ items });
  }

  // 以下工具仅针对当前登录用户，userId 来自 Supabase Auth 校验，不由模型指定
  if (["get_my_profile", "get_my_favorites", "get_my_unread_messages"].includes(name)) {
    if (!userId || !userToken) return JSON.stringify({ error: "用户未登录，请先登录后再问" });
    if (name === "get_my_profile") {
      const data = await fetchJson(url + "/rest/v1/profiles?select=uid,nickname,points,streak,title,bio&id=eq." + encodeURIComponent(userId), userToken, anonKey);
      const p = Array.isArray(data.data) ? data.data[0] : null;
      if (!p) return JSON.stringify({ error: "尚未找到个人资料" });
      const pts = Number(p.points) || 100;
      const level = Math.floor(Math.log2(Math.max(pts, 100) / 100)) + 1;
      return compact({ uid: p.uid, nickname: p.nickname, level, points: pts, streak: p.streak, title: p.title });
    }
    if (name === "get_my_favorites") {
      const lim = clampLimit(a.limit, 10, 20);
      const data = await fetchJson(url + "/rest/v1/post_reactions?select=post_id,created_at&user_id=eq." + encodeURIComponent(userId) + "&kind=eq.favorite&order=created_at.desc&limit=" + lim, userToken, anonKey);
      const items = (Array.isArray(data.data) ? data.data : []).map(x => ({ title: builtinTitle(x.post_id), created_at: x.created_at }));
      return compact({ count: items.length, items });
    }
    if (name === "get_my_unread_messages") {
      const data = await fetchJson(url + "/rest/v1/messages?select=id&receiver_id=eq." + encodeURIComponent(userId) + "&read=eq.false&limit=100", userToken, anonKey);
      return compact({ unread_count: Array.isArray(data.data) ? data.data.length : 0 });
    }
  }

  return JSON.stringify({ error: "不支持的工具" });
}

async function zhipuRequest(key, body) {
  return await fetch(ZHIPU_URL, {
    method: "POST",
    headers: { Authorization: "Bearer " + key, "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
}

function sseFromText(text) {
  const enc = new TextEncoder();
  const chars = Array.from(String(text || ""));
  const chunks = [];
  for (let i = 0; i < chars.length; i += 12) {
    chunks.push(enc.encode("data: " + JSON.stringify({ choices: [{ delta: { content: chars.slice(i, i + 12).join("") } }] }) + "\n\n"));
  }
  chunks.push(enc.encode("data: [DONE]\n\n"));
  let i = 0;
  return new Response(new ReadableStream({
    async pull(controller) {
      if (i >= chunks.length) { controller.close(); return; }
      controller.enqueue(chunks[i++]);
      if (i < chunks.length) await new Promise(r => setTimeout(r, 10));
    },
  }), {
    status: 200,
    headers: { ...CORS, "Content-Type": "text/event-stream; charset=utf-8", "Cache-Control": "no-cache" },
  });
}

async function streamAnswer(key, messages, diagnose) {
  let upstream = null;
  let lastStatus = 0;
  let lastDetail = "";
  for (const model of MODELS) {
    const r = await zhipuRequest(key, {
      model,
      stream: true,
      temperature: 0.6,
      max_tokens: 2048,
      messages: [{ role: "system", content: SITE_GUIDE }, ...messages],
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
}

serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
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

  let messages = [];
  let diagnose = false;
  try {
    const body = await req.json();
    diagnose = body?.diagnose === true;
    if (!Array.isArray(body?.messages) || body.messages.length === 0) throw new Error("empty");
    messages = body.messages.slice(-12).map(m => ({
      role: m?.role === "assistant" ? "assistant" : "user",
      content: String(m?.content ?? "").slice(0, 1500),
    }));
  } catch {
    return new Response(JSON.stringify({ error: ERR_MSG }), {
      status: 400,
      headers: { ...CORS, "Content-Type": "application/json" },
    });
  }

  const authHeader = req.headers.get("authorization") || "";
  const anonKey = req.headers.get("apikey") || authHeader.replace(/^Bearer\s+/i, "") || "";
  const userToken = (req.headers.get("x-user-access-token") || "").trim();
  const baseUrl = Deno.env.get("SUPABASE_URL") || DEFAULT_URL;
  const sysMessages = [{ role: "system", content: SITE_GUIDE }, ...messages];

  try {
    // 校验用户登录令牌（由 Supabase Auth 验证，不自行解析 JWT）
    let userId = "";
    if (userToken && anonKey) {
      try {
        const u = await fetchJson(baseUrl.replace(/\/+$/, "") + "/auth/v1/user", userToken, anonKey);
        userId = String(u.data?.id || "");
      } catch (e) {
        userId = "";
      }
    }

    // 第一轮：非流式，询问模型是否需要查询数据库
    let plan = null;
    let firstStatus = 0;
    let firstDetail = "";
    let availableTools = false;
    for (const model of MODELS) {
      const r = await zhipuRequest(key, {
        model,
        stream: false,
        temperature: 0.3,
        max_tokens: 1024,
        tools: TOOLS,
        tool_choice: "auto",
        messages: sysMessages,
      });
      if (r.ok) {
        plan = await r.json();
        availableTools = true;
        break;
      }
      firstStatus = r.status;
      firstDetail = (await r.text()).slice(0, 300);
      console.error("zhipu tool round failed", model, r.status, firstDetail);
      if (r.status !== 404 && r.status !== 402 && r.status !== 429 && r.status !== 503) break;
    }

    // 模型不支持工具或上游限流：降级为纯流式手册问答
    if (!availableTools || !plan) {
      return diagnose
        ? new Response(JSON.stringify({ error: ERR_MSG, code: firstStatus, detail: firstDetail }), {
            status: 502, headers: { ...CORS, "Content-Type": "application/json" },
          })
        : await streamAnswer(key, messages, false);
    }

    const choice = Array.isArray(plan.choices) ? plan.choices[0] : null;
    const msg = choice && choice.message ? choice.message : {};
    const calls = Array.isArray(msg.tool_calls) ? msg.tool_calls.slice(0, 3) : [];

    // 无需查库：直接把这一轮结果按流式格式吐给前端，保持打字效果
    if (!calls.length) {
      return sseFromText(msg.content || "");
    }

    const ctx = { baseUrl, anonKey, userToken, userId };
    const toolResults = [];
    for (const c of calls) {
      const fn = c.function || {};
      let args = {};
      try { args = typeof fn.arguments === "string" ? JSON.parse(fn.arguments) : (fn.arguments || {}); } catch (e) { args = {}; }
      let content;
      try {
        content = await runTool(fn.name, args, ctx);
      } catch (e) {
        content = JSON.stringify({ error: "查询失败" });
      }
      toolResults.push({ role: "tool", tool_call_id: c.id, name: fn.name, content });
    }

    // 第二轮：带工具结果，流式生成最终回答
    const finalMessages = [...sysMessages, { role: "assistant", content: msg.content || "", tool_calls: calls }, ...toolResults];
    const finalResp = await zhipuRequest(key, {
      model: plan.model || MODELS[0],
      stream: true,
      temperature: 0.6,
      max_tokens: 2048,
      messages: finalMessages,
    });
    if (finalResp.ok && finalResp.body) {
      return new Response(finalResp.body, {
        status: 200,
        headers: { ...CORS, "Content-Type": "text/event-stream; charset=utf-8", "Cache-Control": "no-cache" },
      });
    }
    console.error("zhipu final round failed", finalResp.status, (await finalResp.text()).slice(0, 300));
    return await streamAnswer(key, finalMessages.filter(m => m.role !== "tool"), diagnose);
  } catch (e) {
    console.error("ai function error", String(e));
    return new Response(JSON.stringify(diagnose
      ? { error: ERR_MSG, code: 0, detail: String(e).slice(0, 300) }
      : { error: ERR_MSG }), {
      status: 502,
      headers: { ...CORS, "Content-Type": "application/json" },
    });
  }
});
