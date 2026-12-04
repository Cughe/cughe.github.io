/* 轻量 Markdown 渲染：标题 / 粗体 / 斜体 / 行内码 / 链接 / 图片 / 列表 / 引用 / 分割线
 * 仅用于本站说明、关于我们、加入我们、如何投稿等内容页。 */
(function (global) {
    function esc(s) {
        return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
    }
    function inline(s) {
        s = esc(s);
        s = s.replace(/`([^`]+)`/g, '<code>$1</code>');
        s = s.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
        s = s.replace(/(^|[^*])\*([^*]+)\*/g, '$1<em>$2</em>');
        // [文字](链接)：允许本站相对路径与 http(s)
        s = s.replace(/\[([^\]]+)\]\(([^)]+)\)/g, function (m, text, href) {
            var h = String(href).trim();
            if (/^(javascript|data|vbscript):/i.test(h)) return text;
            return '<a href="' + h.replace(/"/g, '%22') + '">' + text + '</a>';
        });
        return s;
    }
    function render(md) {
        var lines = String(md || '').split(/\r?\n/);
        var out = [], inUl = false, inOl = false;
        function closeLists() {
            if (inUl) { out.push('</ul>'); inUl = false; }
            if (inOl) { out.push('</ol>'); inOl = false; }
        }
        lines.forEach(function (raw) {
            var line = raw.trim();
            if (!line) { closeLists(); return; }
            if (/^(-{3,}|\*{3,})$/.test(line)) { closeLists(); out.push('<hr>'); return; }
            var h = line.match(/^(#{1,6})\s+(.*)$/);
            if (h) { closeLists(); var lv = h[1].length; out.push('<h' + lv + '>' + inline(h[2]) + '</h' + lv + '>'); return; }
            if (/^>\s?/.test(line)) { closeLists(); out.push('<blockquote>' + inline(line.replace(/^>\s?/, '')) + '</blockquote>'); return; }
            var ul = line.match(/^[-*+]\s+(.*)$/);
            if (ul) { if (inOl) { out.push('</ol>'); inOl = false; } if (!inUl) { out.push('<ul>'); inUl = true; } out.push('<li>' + inline(ul[1]) + '</li>'); return; }
            var ol = line.match(/^\d+[.)]\s+(.*)$/);
            if (ol) { if (inUl) { out.push('</ul>'); inUl = false; } if (!inOl) { out.push('<ol>'); inOl = true; } out.push('<li>' + inline(ol[1]) + '</li>'); return; }
            closeLists();
            out.push('<p>' + inline(line) + '</p>');
        });
        closeLists();
        return out.join('\n');
    }
    global.MD = { render: render, esc: esc };
})(typeof window !== 'undefined' ? window : this);
