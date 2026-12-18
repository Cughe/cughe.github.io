-- ########## supabase-qm.sql  ##########
-- 皮蛋大集目录（社区）：qm_entries 表 + RLS + 初始数据（可重复执行，幂等）
-- 公开可浏览、可下载 qmdata.txt；只有 qm_editor 权限可增改删。
-- 依赖：Supabase 权限系统 / is_site_owner() / has_permission()

-- ========== 1. 权限项加入 qm_editor ==========
alter table public.user_permissions drop constraint if exists user_permissions_permission_check;
alter table public.user_permissions add constraint user_permissions_permission_check
  check (permission in ('home_editor', 'article_reviewer', 'title_reviewer', 'gallery_manager', 'qm_editor'));

-- ========== 2. 目录表 ==========
create table if not exists public.qm_entries (
  qmid bigint primary key,
  title text not null,
  authors text[] not null default '{}',
  remark text not null default '',
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null
);

alter table public.qm_entries enable row level security;

drop policy if exists qm_entries_select_public on public.qm_entries;
create policy qm_entries_select_public on public.qm_entries
  for select using (true);

drop policy if exists qm_entries_insert_editor on public.qm_entries;
create policy qm_entries_insert_editor on public.qm_entries
  for insert to authenticated
  with check (public.has_permission('qm_editor'));

drop policy if exists qm_entries_update_editor on public.qm_entries;
create policy qm_entries_update_editor on public.qm_entries
  for update to authenticated
  using (public.has_permission('qm_editor'))
  with check (public.has_permission('qm_editor'));

drop policy if exists qm_entries_delete_editor on public.qm_entries;
create policy qm_entries_delete_editor on public.qm_entries
  for delete to authenticated
  using (public.has_permission('qm_editor'));

grant select on public.qm_entries to anon, authenticated;
grant insert, update, delete on public.qm_entries to authenticated;

-- ========== 3. 初始数据 ==========
-- 已存在 QMID 不覆盖，避免执行本脚本时冲掉网站上的编辑。
insert into public.qm_entries (qmid, title, authors, remark) values
(1,'双向字记载',ARRAY['嘎'],''),
(2,'地球稗书·与三体',ARRAY['TV'],''),
(3,'炼金',ARRAY['嘎'],''),
(4,'炼金II',ARRAY['嘎'],''),
(5,'秦始皇记',ARRAY['舍'],''),
(6,'秦始皇记next',ARRAY['舍'],''),
(7,'炼金IV',ARRAY['嘎'],''),
(8,'炼金V',ARRAY['嘎'],''),
(9,'试说星欲',ARRAY['嘎'],''),
(10,'炼金VI',ARRAY['嘎'],''),
(11,'炼金C',ARRAY['嘎'],''),
(12,'唐人正传',ARRAY['嘎'],''),
(13,'与否共射',ARRAY['王mc'],''),
(14,'十二月二十六日新年题诗',ARRAY['嘎'],''),
(15,'AQZZ',ARRAY['大'],''),
(16,'英语作文',ARRAY['大'],''),
(17,'小论·可人呢',ARRAY['嘎'],''),
(18,'金钱的味道',ARRAY['QT'],''),
(19,'奇异传1',ARRAY['QT'],''),
(20,'奇异传2',ARRAY['QT'],''),
(21,'奇异传3',ARRAY['QT'],''),
(22,'奇异传4',ARRAY['QT'],''),
(23,'奇异传5',ARRAY['QT'],''),
(24,'奇异传6',ARRAY['QT'],''),
(25,'奇异传7',ARRAY['QT'],''),
(26,'奇异传8',ARRAY['QT'],''),
(27,'奇异传9',ARRAY['QT'],''),
(28,'奇异传10',ARRAY['嘎'],''),
(29,'奇异传11',ARRAY['QT'],''),
(30,'奇异传12',ARRAY['嘎'],''),
(31,'奇异传13',ARRAY['QT'],''),
(32,'奇异传14',ARRAY['QT'],''),
(33,'奇异传15',ARRAY['QT'],''),
(34,'奇异传16',ARRAY['QT'],''),
(35,'为何“杀鸡儆猴”？',ARRAY['嘎'],''),
(36,'作业阴谋论',ARRAY['嘎'],''),
(37,'社会的悲哀',ARRAY['嘎'],''),
(38,'欲',ARRAY['嘎'],''),
(39,'Tq的压力（N）',ARRAY['嘎'],''),
(40,'关于Tq在2026年9月11日9点整前后所讲之话',ARRAY['嘎'],''),
(41,'小论·序',ARRAY['嘎'],''),
(42,'小论·序三',ARRAY['嘎'],''),
(43,'论·《论<“小论”·序·三>》',ARRAY['大'],''),
(44,'书生诗',ARRAY['嘎'],''),
(45,'小论·本心',ARRAY['嘎'],''),
(46,'小论·序二',ARRAY['嘎'],''),
(47,'小论·生&死',ARRAY['嘎'],''),
(48,'我该向着哪里',ARRAY['嘎'],''),
(49,'小论·表面',ARRAY['嘎'],''),
(50,'小论·本心II',ARRAY['嘎'],''),
(51,'秋天',ARRAY['嘎'],''),
(52,'小论·学过与否',ARRAY['嘎'],''),
(53,'阳光的背面一、利鹰帝国',ARRAY['嘎'],''),
(54,'阳光的背面二、生活',ARRAY['嘎'],''),
(55,'阳光的背面三、命案',ARRAY['嘎'],''),
(56,'阳光的背面四、露面',ARRAY['嘎'],''),
(57,'阳光的背面五、腐败',ARRAY['嘎'],''),
(58,'阳光的背面六、声音',ARRAY['嘎'],''),
(59,'信竞',ARRAY['嘎'],''),
(60,'房',ARRAY['嘎'],''),
(61,'山头骑马',ARRAY['嘎'],''),
(62,'谈古代钱币',ARRAY['嘎'],''),
(63,'谓量之惑',ARRAY['嘎'],''),
(64,'小论·反对',ARRAY['嘎'],''),
(65,'小论·意义（重写）',ARRAY['嘎'],''),
(66,'一·抄&批·培根随笔·蒲隆译',ARRAY['嘎'],''),
(67,'小论·真理',ARRAY['嘎'],''),
(68,'言逸·昨夜作业',ARRAY['嘎'],''),
(69,'言逸·渡山',ARRAY['嘎'],''),
(70,'言逸杂序',ARRAY['嘎'],''),
(71,'阳光的背面七、美梦',ARRAY['嘎'],''),
(72,'表面人生的几大悲哀',ARRAY['嘎'],''),
(73,'无题（又名“面子”）',ARRAY['嘎'],''),
(74,'小论·Cuhge国从麦块分离',ARRAY['嘎'],''),
(75,'公信力何在',ARRAY['嘎'],''),
(76,'小论·规则',ARRAY['嘎'],''),
(77,'赞elder-guardion于09202之文章',ARRAY['嘎'],''),
(78,'阳光的背面八、麻烦',ARRAY['嘎'],''),
(79,'阳光的背面九、信',ARRAY['嘎'],''),
(80,'Compare',ARRAY['嘎'],''),
(81,'朽木不可雕',ARRAY['大'],''),
(82,'续《囫囵吞枣》',ARRAY['大'],''),
(83,'吃tur',ARRAY['大'],''),
(84,'A FUN&USEFUL LANGUAGE',ARRAY['大'],''),
(85,'套娃字说明',ARRAY['大'],''),
(86,'yep代yes条约',ARRAY['大'],''),
(87,'明日の凶杀',ARRAY['大'],''),
(88,'诗合',ARRAY['大'],''),
(89,'D的故事',ARRAY['大'],''),
(90,'路遥随谈录·朕说上联你对下联',ARRAY['大','大''s dad'],''),
(91,'暗号',ARRAY['大'],''),
(92,'证：不思不学风险高',ARRAY['大'],''),
(93,'问长者（一）',ARRAY['大'],''),
(94,'藏经石',ARRAY['大'],''),
(95,'圖畫大（の）集',ARRAY['大'],''),
(96,'Q的世界观',ARRAY['大'],''),
(97,'Cughe语法（DD版）',ARRAY['大'],''),
(98,'舌音',ARRAY['大'],''),
(99,'TAの故事（一）',ARRAY['大'],''),
(100,'TAの故事（一）easy版',ARRAY['大'],''),
(101,'修正带四言',ARRAY['嘎'],''),
(102,'《论》·大标题',ARRAY['大'],''),
(103,'《论》·好',ARRAY['大'],''),
(104,'《论·序》',ARRAY['大'],''),
(105,'虾说·序',ARRAY['大'],''),
(106,'本·序',ARRAY['大'],''),
(107,'新辞·上学',ARRAY['大'],''),
(108,'MEN&BEES',ARRAY['大'],''),
(109,'凡间所见·引子',ARRAY['大'],''),
(110,'凡间所见·（1）',ARRAY['大'],''),
(111,'凡间所见·（2）',ARRAY['大'],''),
(112,'凡间所见·（3）',ARRAY['大'],''),
(113,'凡间所见·（4）',ARRAY['大'],'残'),
(114,'纽斯',ARRAY['大'],''),
(115,'哈！哈，哈？',ARRAY['大'],''),
(116,'蓝莓巧克力苏打饼干一、东行漫记',ARRAY['舍','熊'],''),
(117,'蓝莓巧克力苏打饼干二、比特萝卜和鸸鹋汉堡',ARRAY['舍','熊'],''),
(118,'蓝莓巧克力苏打饼干三、西班牙人的金币',ARRAY['舍','熊'],''),
(119,'蓝莓巧克力苏打饼干四、游荡',ARRAY['舍','熊'],''),
(120,'蓝莓巧克力苏打饼干五、大宇宙百科知识',ARRAY['舍','熊'],''),
(121,'蓝莓巧克力苏打饼干六、东骡马帝国',ARRAY['舍','熊'],''),
(122,'理性与非理性一、关于上帝',ARRAY['E4'],''),
(123,'理性与非理性二、关于理性与非理性',ARRAY['E4'],''),
(124,'理性与非理性三、宇宙之根源，世界之起始',ARRAY['E4'],''),
(125,'理性与非理性四、神话所蕴藏之物',ARRAY['E4'],''),
(126,'理性与非理性五、人类之起源',ARRAY['E4'],''),
(127,'理性与非理性六、灵魂、精神与思考',ARRAY['E4'],''),
(128,'理性与非理性七、轮回',ARRAY['E4'],''),
(129,'理性与非理性八、伟大的科学',ARRAY['E4'],''),
(130,'理性与非理性九、神学与哲学',ARRAY['E4'],''),
(131,'理性与非理性十、万物之本质',ARRAY['E4'],''),
(132,'共有知识与公共知识',ARRAY['嘎'],''),
(133,'客观还是主观',ARRAY['嘎'],''),
(134,'怪梦诗集',ARRAY['嘎'],''),
(135,'好诗·其二',ARRAY['舍'],''),
(136,'泊北极·好诗·其五',ARRAY['舍'],''),
(137,'桀人（又名《哈（hǎ）人》）',ARRAY['嘎'],''),
(138,'锑寇',ARRAY['嘎'],''),
(139,'Q''s 分类',ARRAY['嘎'],''),
(140,'好诗·赠熊·其六',ARRAY['舍'],''),
(141,'隔离',ARRAY['嘎'],''),
(142,'科幻文言文（一）',ARRAY['舍'],''),
(143,'杂志笔记',ARRAY['大'],''),
(144,'他人',ARRAY['嘎'],''),
(145,'关于英格兰队与凯恩的前景',ARRAY['QT'],''),
(146,'七村记',ARRAY['大','嘎'],''),
(147,'antijodi',ARRAY['嘎'],''),
(148,'ANTI-作业',ARRAY['嘎'],''),
(149,'言逸·诗言十三·其一',ARRAY['嘎'],''),
(150,'为何要学英语',ARRAY['QT'],''),
(151,'好诗·其一',ARRAY['舍'],''),
(152,'好诗·其三·咏熊',ARRAY['舍'],''),
(153,'好事·好诗·其四',ARRAY['舍'],''),
(154,'炼金VII',ARRAY['嘎'],''),
(155,'作文投稿',ARRAY['大'],''),
(156,'方言&婴语',ARRAY['大'],''),
(157,'赤兔重生',ARRAY['大'],''),
(158,'朱氏风云',ARRAY['大'],''),
(159,'清醒梦·引序',ARRAY['嘎'],''),
(160,'圆1',ARRAY['xp'],''),
(161,'圆',ARRAY['大'],''),
(162,'水',ARRAY['大'],''),
(163,'雨与泪',ARRAY['大'],''),
(164,'窗外',ARRAY['大'],''),
(165,'声母转化表',ARRAY['大','嘎'],''),
(166,'M——C语言',ARRAY['大'],''),
(167,'winter对话录',ARRAY['嘎'],''),
(168,'兵法笔记',ARRAY['大'],''),
(169,'先人谈·引子',ARRAY['大'],''),
(170,'神奇！',ARRAY['大'],''),
(171,'圆圈',ARRAY['嘎'],''),
(172,'哦',ARRAY['嘎'],''),
(173,'检讨书',ARRAY['QT'],''),
(174,'造船记',ARRAY['嘎'],''),
(175,'闲雅·（一）',ARRAY['大'],''),
(176,'模拟考前·妄想曲',ARRAY['嘎'],''),
(177,'模拟考中·吃',ARRAY['嘎'],''),
(178,'期末考后·圈',ARRAY['嘎'],''),
(179,'开学前·困',ARRAY['嘎'],''),
(180,'英才艸木大典·序言',ARRAY['大'],''),
(181,'英才艸木大典·帝序',ARRAY['大'],''),
(182,'英才艸木大典·正文',ARRAY['大'],''),
(183,'因下雨无法进行课外活动',ARRAY['嘎'],''),
(184,'“饮料时代”再度掘起？',ARRAY['嘎'],''),
(185,'地下室密码泄露？',ARRAY['嘎'],''),
(186,'土豆主义万岁！',ARRAY['嘎'],''),
(187,'运动会！',ARRAY['嘎'],''),
(188,'杨迪元：李沛宸暗杀未遂，反被老师惩治',ARRAY['小π'],''),
(189,'蒋昱航捡到十元钱买水',ARRAY['嘎'],''),
(190,'学校杂诗（其一）',ARRAY['QT'],''),
(191,'秋天',ARRAY['熊'],'残'),
(192,'因流感而隔离',ARRAY['嘎'],''),
(193,'表演风采',ARRAY['嘎'],''),
(194,'秋假！秋假！',ARRAY['嘎'],''),
(195,'苦力怕（其一）',ARRAY['舍'],''),
(196,'村民（其一）',ARRAY['舍'],''),
(197,'Sixteenのtaste',ARRAY['嘎'],''),
(198,'食堂&教室',ARRAY['嘎'],''),
(200,'如果让我写家乡',ARRAY['嘎'],''),
(201,'皮球之义与嘎枝',ARRAY['嘎'],''),
(202,'第十三个纪元',ARRAY['嘎'],''),
(203,'一月十五日下午第一节课下课录',ARRAY['嘎'],''),
(204,'又被占了',ARRAY['嘎'],''),
(205,'单线同路反行',ARRAY['嘎'],''),
(206,'月罚十掌',ARRAY['嘎'],''),
(207,'混乱的麦块生物',ARRAY['嘎'],''),
(208,'Ta的情趣',ARRAY['QT'],''),
(209,'人生所需',ARRAY['嘎'],''),
(210,'有的时候吧感觉',ARRAY['嘎'],''),
(211,'Mab（N）',ARRAY['嘎'],''),
(212,'此文致某位自大的揣测者',ARRAY['嘎'],''),
(213,'狂艹集·为什么要学政治？',ARRAY['大'],''),
(214,'狂艹集·论六字箴言',ARRAY['大'],''),
(215,'乡思',ARRAY['熊'],''),
(216,'写作练习（一）',ARRAY['熊'],''),
(218,'麦块新语',ARRAY['E4'],''),
(219,'麦块生物百科全书',ARRAY['E4'],''),
(220,'运动会纪事',ARRAY['E4'],''),
(221,'引子·论我的精神状态',ARRAY['X1'],''),
(222,'当代xiaoziyi11精神状态良好',ARRAY['X1'],''),
(223,'圆',ARRAY['xp'],''),
(224,'人类文明有他算是凶多吉少了',ARRAY['X1'],''),
(225,'月光下的一天',ARRAY['X1'],''),
(226,'都怪ZYC',ARRAY['X1'],''),
(227,'人类文明有他算是凶多吉少了2.0',ARRAY['X1'],''),
(228,'182F条约',ARRAY['X1'],''),
(229,'人类文明有他算是凶多吉少了3.0',ARRAY['X1'],''),
(230,'人类文明有他算是凶多吉少了4.0',ARRAY['X1'],''),
(231,'10月16时补充',ARRAY['X1'],''),
(232,'好诗·其九',ARRAY['舍'],''),
(233,'好诗·其十',ARRAY['舍'],''),
(234,'好诗·其十一',ARRAY['舍'],''),
(235,'精品短片文言文其一',ARRAY['舍'],''),
(236,'精品短片文言文其2',ARRAY['舍'],''),
(237,'移山记',ARRAY['熊'],''),
(238,'高档封面出版社九月二十日电',ARRAY['zw'],''),
(239,'人类文明有他算是凶多吉少了5.0',ARRAY['X1'],''),
(240,'关于“存在即合理”',ARRAY['嘎'],''),
(241,'狂艹集·專制',ARRAY['大'],''),
(242,'TA的故事（二）',ARRAY['大'],''),
(243,'三社联办报（1）',ARRAY['大'],''),
(244,'论藏经洞',ARRAY['舍'],''),
(245,'精品短片文言文其3',ARRAY['舍'],''),
(246,'嫑贩剑，有好处',ARRAY['小π'],''),
(247,'《刘伶戒9》续',ARRAY['大'],''),
(248,'怒发冲冠',ARRAY['嘎'],''),
(249,'克经',ARRAY['大'],''),
(250,'纽斯（三）',ARRAY['大'],''),
(251,'纽斯（四）',ARRAY['大'],''),
(252,'纪念牢蒋诞辰136周年与汪兆铭',ARRAY['熊'],''),
(253,'赠“烟瘾大”同志',ARRAY['熊'],''),
(254,'最新科学研究北极篇',ARRAY['舍'],''),
(255,'论文章的分类',ARRAY['舍'],''),
(256,'论棍木',ARRAY['舍'],''),
(257,'滚木',ARRAY['舍'],''),
(258,'偶像',ARRAY['大'],''),
(259,'赠粽子',ARRAY['熊'],''),
(260,'新盲人摸象',ARRAY['熊'],''),
(261,'精短小说集·先自管',ARRAY['嘎'],'不予登记'),
(262,'锚诗·（一）',ARRAY['大'],''),
(263,'精短小说集·扣字眼',ARRAY['嘎'],''),
(264,'林中有奇熊',ARRAY['舍'],''),
(265,'谷景',ARRAY['大'],''),
(266,'精短小说集·要反思',ARRAY['嘎'],''),
(267,'精短小说集·你给我',ARRAY['嘎'],''),
(268,'林中有奇熊（其二）',ARRAY['舍'],''),
(269,'罪',ARRAY['嘎'],''),
(270,'Coder',ARRAY['大'],''),
(271,'牢骚',ARRAY['嘎'],''),
(272,'盲象摸人',ARRAY['舍'],''),
(273,'放大镜',ARRAY['嘎'],''),
(274,'炼金III',ARRAY['嘎'],''),
(275,'科幻文言文（二）',ARRAY['舍'],'')
on conflict (qmid) do nothing;

-- ========== 4. 让后台授权函数接受 qm_editor ==========
create or replace function public.admin_set_permission(
  p_user_id uuid,
  p_permission text,
  p_enabled boolean
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not public.is_site_owner() then raise exception '无权限'; end if;
  if p_user_id is null then raise exception '用户不存在'; end if;
  if p_permission not in ('home_editor', 'article_reviewer', 'title_reviewer', 'gallery_manager', 'qm_editor') then
    raise exception '未知权限';
  end if;

  if p_enabled then
    insert into public.user_permissions (user_id, permission, granted_by)
    values (p_user_id, p_permission, auth.uid())
    on conflict (user_id, permission) do nothing;
  else
    delete from public.user_permissions
    where user_id = p_user_id and permission = p_permission;
  end if;
end;
$$;

grant execute on function public.admin_set_permission(uuid, text, boolean) to authenticated;

notify pgrst, 'reload schema';
