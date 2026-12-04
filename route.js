/* 无后缀路由：访问子页面时地址栏不显示 .html
 * 原理：页面真实加载 .html 文件（脚本/资源全部正常），加载后把地址栏的 .html 抹掉。
 * 直接访问无后缀地址时，由 404.html 的回退脚本取回对应 .html 渲染。
 */
(function () {
    function strip() {
        try {
            var p = location.pathname;
            if (!/\.html$/i.test(p)) return;
            var clean = p.replace(/\.html$/i, '');
            if (clean === '/index') clean = '/';
            history.replaceState(history.state, '', clean + location.search + location.hash);
        } catch (e) {}
    }
    strip();
    window.addEventListener('pageshow', strip);
})();
