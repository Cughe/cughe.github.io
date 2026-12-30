/* 轻量 Markdown 渲染：标题 / 粗体 / 斜体 / 行内码 / 链接 / 列表 / 引用 / 分割线 / 代码块 / 表格
 * 用于本站内容页与 AI 助手消息。 */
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
    function splitRow(line) {
        var s = line.trim().replace(/^\|/, '').replace(/\|$/, '');
        return s.split('|').map(function (c) { return c.trim(); });
    }
    function render(md) {
        var lines = String(md || '').split(/\r?\n/);
        var out = [], inUl = false, inOl = false;
        var inCode = false, codeLang = '', codeLines = [];
        function closeLists() {
            if (inUl) { out.push('</ul>'); inUl = false; }
            if (inOl) { out.push('</ol>'); inOl = false; }
        }
        function flushCode() {
            out.push('<pre' + (codeLang ? ' data-lang="' + esc(codeLang) + '"' : '') + '><code>' +
                esc(codeLines.join('\n')) + '</code></pre>');
            codeLines = []; codeLang = ''; inCode = false;
        }
        for (var i = 0; i < lines.length; i++) {
            var raw = lines[i];
            var line = raw.trim();
            var fence = line.match(/^```([\w+#.-]*)\s*$/);
            if (fence) {
                closeLists();
                if (inCode) flushCode();
                else { inCode = true; codeLang = fence[1] || ''; }
                continue;
            }
            if (inCode) { codeLines.push(raw); continue; }
            if (!line) { closeLists(); continue; }
            if (/^(-{3,}|\*{3,})$/.test(line)) { closeLists(); out.push('<hr>'); continue; }
            var h = line.match(/^(#{1,6})\s+(.*)$/);
            if (h) { closeLists(); var lv = h[1].length; out.push('<h' + lv + '>' + inline(h[2]) + '</h' + lv + '>'); continue; }
            if (/^>\s?/.test(line)) { closeLists(); out.push('<blockquote>' + inline(line.replace(/^>\s?/, '')) + '</blockquote>'); continue; }
            var ul = line.match(/^[-*+]\s+(.*)$/);
            if (ul) { if (inOl) { out.push('</ol>'); inOl = false; } if (!inUl) { out.push('<ul>'); inUl = true; } out.push('<li>' + inline(ul[1]) + '</li>'); continue; }
            var ol = line.match(/^\d+[.)]\s+(.*)$/);
            if (ol) { if (inUl) { out.push('</ul>'); inUl = false; } if (!inOl) { out.push('<ol>'); inOl = true; } out.push('<li>' + inline(ol[1]) + '</li>'); continue; }
            // 表格：表头行 + |---|---| 分隔行
            var next = (lines[i + 1] || '').trim();
            if (/^\|.*\|$/.test(line) && /^\|[\s|:-]+\|$/.test(next) && next.indexOf('-') >= 0) {
                closeLists();
                var heads = splitRow(line);
                i += 2;
                var body = [];
                while (i < lines.length && /^\|.*\|$/.test(lines[i].trim())) {
                    body.push(splitRow(lines[i]));
                    i++;
                }
                i--;
                var thead = '<thead><tr>' + heads.map(function (c) { return '<th>' + inline(c) + '</th>'; }).join('') + '</tr></thead>';
                var tbody = body.length ? '<tbody>' + body.map(function (r) {
                    return '<tr>' + heads.map(function (_, k) { return '<td>' + inline(r[k] || '') + '</td>'; }).join('') + '</tr>';
                }).join('') + '</tbody>' : '';
                out.push('<div class="md-table"><table>' + thead + tbody + '</table></div>');
                continue;
            }
            closeLists();
            out.push('<p>' + inline(line) + '</p>');
        }
        closeLists();
        if (inCode) flushCode();
        return out.join('\n');
    }
    global.MD = { render: render, esc: esc };
})(typeof window !== 'undefined' ? window : this);
