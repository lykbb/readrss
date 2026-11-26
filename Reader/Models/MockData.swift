import Foundation

/// A 阶段模拟资料库。这里的订阅源和文章都不是真实抓取结果，也不会写入数据库。
struct MockLibrary {
    var folders: [Folder]
    var feeds: [Feed]
    var articles: [Article]

    static let sample = MockLibrary.makeSample()
}

private extension MockLibrary {
    static func makeSample() -> MockLibrary {
        let folders = [
            Folder(id: id("11111111-1111-4111-8111-111111111111"), name: "科技", sortIndex: 0),
            Folder(id: id("22222222-2222-4222-8222-222222222222"), name: "新闻", sortIndex: 1),
            Folder(id: id("33333333-3333-4333-8333-333333333333"), name: "设计", sortIndex: 2),
            Folder(id: id("44444444-4444-4444-8444-444444444444"), name: "阅读与文化", sortIndex: 3)
        ]

        let shaoshupai = Feed(
            id: id("aaaaaaaa-0001-4000-8000-000000000001"),
            folderID: folders[0].id,
            title: "少数派",
            monogram: "少",
            colorRed: 0.72, colorGreen: 0.38, colorBlue: 0.28
        )
        let ifanr = Feed(
            id: id("aaaaaaaa-0001-4000-8000-000000000002"),
            folderID: folders[0].id,
            title: "爱范儿",
            monogram: "爱",
            colorRed: 0.18, colorGreen: 0.44, colorBlue: 0.47
        )
        let jiemian = Feed(
            id: id("aaaaaaaa-0001-4000-8000-000000000003"),
            folderID: folders[1].id,
            title: "界面新闻",
            monogram: "界",
            colorRed: 0.24, colorGreen: 0.32, colorBlue: 0.48
        )
        let shejishi = Feed(
            id: id("aaaaaaaa-0001-4000-8000-000000000004"),
            folderID: folders[2].id,
            title: "设计史",
            monogram: "设",
            colorRed: 0.40, colorGreen: 0.45, colorBlue: 0.28
        )
        let zuoan = Feed(
            id: id("aaaaaaaa-0001-4000-8000-000000000005"),
            folderID: folders[3].id,
            title: "左岸读书",
            monogram: "左",
            colorRed: 0.52, colorGreen: 0.28, colorBlue: 0.30
        )
        let gcores = Feed(
            id: id("aaaaaaaa-0001-4000-8000-000000000006"),
            folderID: folders[3].id,
            title: "机核",
            monogram: "机",
            colorRed: 0.30, colorGreen: 0.33, colorBlue: 0.38
        )

        let feeds = [shaoshupai, ifanr, jiemian, shejishi, zuoan, gcores]
        let articles = sampleArticles(feeds: (shaoshupai, ifanr, jiemian, shejishi, zuoan, gcores))
        return MockLibrary(folders: folders, feeds: feeds, articles: articles)
    }

    static func id(_ string: String) -> UUID {
        UUID(uuidString: string) ?? UUID()
    }

    static func day(_ offset: Int, hour: Int, minute: Int) -> Date {
        let calendar = Calendar.current
        let base = calendar.date(byAdding: .day, value: offset, to: Date()) ?? Date()
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base) ?? base
    }

    static func blocks(_ kinds: [ArticleBlock.Kind]) -> [ArticleBlock] {
        kinds.map { ArticleBlock(id: UUID(), kind: $0) }
    }

    static func sampleArticles(feeds: (Feed, Feed, Feed, Feed, Feed, Feed)) -> [Article] {
        let (shaoshupai, ifanr, jiemian, shejishi, zuoan, gcores) = feeds

        return [
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000001"),
                feedID: shaoshupai.id,
                title: "如何打造一套真正属于自己的阅读系统",
                author: "陈可",
                publishedAt: day(0, hour: 9, minute: 18),
                excerpt: "把收藏、稍后阅读和真正读完分开，阅读系统才会开始为你工作，而不是变成另一个待办堆。",
                blocks: blocks([
                    .cover(MockCover(caption: "阅读系统的核心不是工具，而是你愿意反复回来的那条路径。", symbolName: "books.vertical", colorRed: 0.45, colorGreen: 0.30, colorBlue: 0.24)),
                    .paragraph("很多人以为自己缺一个更好的阅读应用。用了一段时间才会发现，真正缺的是一套经得起日常打扰的办法：文章从哪里来，什么时候读，读完以后放在哪里。"),
                    .paragraph("如果只是把链接保存下来，收藏夹会很快变成仓库。过了两周再打开，标题还在，阅读的动机已经消失。问题通常不在存储，而在你没有给不同状态的文章安排不同的出口。"),
                    .heading("先把三条路径分开"),
                    .paragraph("我现在只保留三条清晰的路。订阅源负责发现，稍后阅读负责今天或明天一定要看完的内容，笔记只留给那些读完后仍然想引用的句子。三条路不要混用。发现的节奏可以快，保存的动作可以轻，但进入笔记之前，必须先把文章读完。"),
                    .bullets([
                        "订阅源用来浏览和筛选，而不是囤积。",
                        "稍后阅读应该短，最好能在两天内清空。",
                        "笔记里只放自己的话，以及真正会被再次用到的原文。"
                    ]),
                    .quote("一个好用的阅读系统，应该让你在想起来的时候找得到，而不是让你每天花时间管理它。"),
                    .paragraph("这也是为什么我更倾向把资料放在自己的电脑上。同步可以后补，导出必须随时能做。工具可以换，已经读过、划过、写下的内容不该被锁在某个账号里。")
                ]),
                isUnread: true,
                isStarred: false,
                isLater: false
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000002"),
                feedID: ifanr.id,
                title: "苹果备忘录为什么到现在还是那么好用",
                author: "林舟",
                publishedAt: day(0, hour: 8, minute: 5),
                excerpt: "它几乎没有设计感很强的装饰，却一直能让人安心写下东西。秘密往往在材质、间距和克制里。",
                blocks: blocks([
                    .paragraph("备忘录很少让人惊叹，可它也很少让人卡住。打开窗口，三栏已经在那里：左边是文件夹，中间是列表，右边是正在写的内容。你不需要学习新的布局，也不需要先决定这则笔记该属于哪个工作流。"),
                    .paragraph("这种好用，常常被说成没有设计。其实恰恰相反。系统字体、系统符号、浅灰的选中态、恰到好处的信息密度，都在告诉你：这是这台电脑上的一部分，不是一张被镶进窗口里的网页。"),
                    .heading("克制是一种能力"),
                    .paragraph("很多笔记工具喜欢用卡片、渐变和大圆角制造精致感。它们在截图里很好看，用上一个月却容易让人疲劳。备忘录把装饰降到最低，把精力留给文字本身。你看到的层次来自字号、字重和次要色，而不是阴影。"),
                    .paragraph("对阅读应用来说，这是值得反复看的一课。阅读界面可以精致，但精致应当来自对齐、留白和字体，而不是来自又一层包装。")
                ]),
                isUnread: true,
                isStarred: false,
                isLater: false
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000003"),
                feedID: jiemian.id,
                title: "开源软件正在重新定义个人工具",
                author: "赵闻",
                publishedAt: day(0, hour: 7, minute: 42),
                excerpt: "当个人工具开始可以被检查、修改和带走，用户对软件的信任方式也会一起改变。",
                blocks: blocks([
                    .paragraph("过去十年，个人工具大多以订阅服务的形式出现。它们好用，也更快迭代，但代价是数据、工作流甚至使用习惯都被留在别人的服务器上。"),
                    .paragraph("开源并不是自动更好，它只是把检查的权利交还给使用者。你可以看它如何存储文件，是否悄悄发送统计，会不会在某天改变收费方式后把出口收走。就算你从来都不读源代码，这种可能性本身就会改变产品与用户的关系。"),
                    .paragraph("对阅读器这类每天都要打开的软件来说，开源和本地优先是同一件事的两面：我愿意把时间交给这个工具，是因为我还能够把内容带走。")
                ]),
                isUnread: false,
                isStarred: false,
                isLater: false
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000004"),
                feedID: shejishi.id,
                title: "克制，是界面设计里最难的手艺",
                author: "沈秋",
                publishedAt: day(-1, hour: 21, minute: 16),
                excerpt: "少做装饰并不等于少做设计。真正的克制，是知道每一处颜色、圆角和动画为什么存在。",
                blocks: blocks([
                    .cover(MockCover(caption: "少一些表面的热闹，文字和结构才会重新被看见。", symbolName: "square.stack.3d.up", colorRed: 0.38, colorGreen: 0.42, colorBlue: 0.30)),
                    .paragraph("新手设计师常把空白当成还没完成的区域，于是往里面填卡片、描边和渐变。页面很快看起来很满，却说不清哪里才是重点。"),
                    .paragraph("克制不是把所有东西都做成灰色。它要求你先决定什么值得被看见，再让其他元素退到足够安静的位置。系统选中色已经能够承担几乎全部交互强调，这时再加一条品牌色，就应该非常吝啬。"),
                    .quote("如果拿掉这个颜色、这个阴影、这个动效，界面仍然清楚，那它多半一开始就不该出现。"),
                    .paragraph("阅读产品尤其如此。读者打开窗口是为了把一篇文章看完，不是为了欣赏你的组件库。当正文开始被装饰抢戏，设计就走远了。")
                ]),
                isUnread: true,
                isStarred: true,
                isLater: false
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000005"),
                feedID: zuoan.id,
                title: "深度阅读正在变少，还是正在变慢",
                author: "周晚",
                publishedAt: day(-1, hour: 16, minute: 4),
                excerpt: "我们也许不是读得更少，而是更难进入需要连续注意力的那种读法。",
                blocks: blocks([
                    .paragraph("人们常说现在没人读书了。可打开任何一台手机，文字的数量其实多得惊人。变化的不是文字消失，而是阅读被切成了更短的片段，并且随时会被下一条打断。"),
                    .paragraph("深度阅读需要一段不被通知踩碎的时间。它也需要一个不容易把你推向下一条的界面。如果窗口里到处都是推荐、徽章和闪动的提示，你很难在一段话上停留足够久。"),
                    .paragraph("所以我越来越看重那些看起来有点老派的阅读器。它们不着急，不把文章拆成表演，也允许你读到一半把窗口关掉，明天再从同一段继续。")
                ]),
                isUnread: true,
                isStarred: false,
                isLater: true
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000006"),
                feedID: gcores.id,
                title: "当信息流开始替你决定看什么",
                author: "韩牧",
                publishedAt: day(-1, hour: 11, minute: 30),
                excerpt: "推荐算法很擅长填满空隙，却不一定擅长帮你建立自己的判断。",
                blocks: blocks([
                    .paragraph("信息流的承诺是减少选择。你不必决定今天看什么，窗口会一直补上新的内容。这种方便很真实，代价也逐渐变得清楚：你越来越难回答，这些东西是怎么来到你面前的。"),
                    .paragraph("订阅是另一种逻辑。你先选择来源，再在一个相对稳定的列表里决定读哪一篇。它没有那么刺激，但会把选择权放回你手里。"),
                    .paragraph("这两种方式不必互相取消。需要漫游的时候，可以走进信息流；需要形成自己的判断时，应该回到一份你认识的来源清单。")
                ]),
                isUnread: false,
                isStarred: false,
                isLater: false
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000007"),
                feedID: shaoshupai.id,
                title: "为什么越来越多人把资料放回自己的电脑",
                author: "许南",
                publishedAt: day(-3, hour: 19, minute: 48),
                excerpt: "不是所有人都在反对云，而是有人开始意识到，常用资料至少该有一份自己能控制的拷贝。",
                blocks: blocks([
                    .paragraph("把资料放在云端曾经代表先进。它解决了换设备、忘备份和远程协作的许多问题。可当服务更改条款、提高价格或者直接关闭，那种方便就会反过来变成风险。"),
                    .heading("本地优先不是拒绝同步"),
                    .paragraph("本地优先的意思是：文件的第一份真实拷贝在你自己的设备上，同步是附加能力，而不是前提。没有网络时，阅读、搜索和笔记仍然可用。有网络时，你可以选择把它们带到另一台电脑。"),
                    .paragraph("对阅读器来说，这意味着文章正文、阅读状态和以后的划线，都应该先落到本地数据库和缓存目录里。云同步可以后做，但不能反过来让没有账号的人无法阅读。")
                ]),
                isUnread: true,
                isStarred: false,
                isLater: false
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000008"),
                feedID: ifanr.id,
                title: "我需要的其实不是更多功能",
                author: "方知",
                publishedAt: day(-4, hour: 10, minute: 12),
                excerpt: "换过一轮阅读应用之后，我发现自己真正想要的只是打开快、读得舒服、离开时还能把内容带走。",
                blocks: blocks([
                    .paragraph("新工具总是带着新功能到来：智能分类、自动摘要、满屏幕的推荐和分享。试用前几天会很新鲜，两周以后，你还是会回到那几件最基本的事：订阅、打开、读完、偶尔存一句。"),
                    .paragraph("功能多并不等于更强。每多一个入口，就多一个让视线离开正文的理由。我后来给自己定了一个很简单的标准：如果一个功能不能让我把文章读得更好，或者把读过的东西找回来更容易，那它就不该放在主界面上。"),
                    .quote("先把最常见的动作做好，再去考虑那些听起来很聪明的附加能力。")
                ]),
                isUnread: false,
                isStarred: true,
                isLater: false
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000009"),
                feedID: shejishi.id,
                title: "三栏布局为何经久不衰",
                author: "梁青",
                publishedAt: day(-7, hour: 14, minute: 20),
                excerpt: "邮件、备忘录、阅读器反复使用同一结构，是因为它把选择和专注分成了清楚的两步。",
                blocks: blocks([
                    .paragraph("左栏负责地点，中栏负责选择，右栏负责停留。这个结构几乎没有戏剧性，却非常耐用。人们在邮箱里学会了它，在备忘录里继续使用它，于是打开阅读器时也不需要重新学习。"),
                    .paragraph("三栏的关键是栏宽可以被拖动，以及每一栏都只做一件事。左栏一旦开始堆功能入口，中栏一旦变成卡片瀑布，右栏一旦被助手挤占，结构就会塌掉。"),
                    .paragraph("所以新的阅读器不必发明第四种主栏。把这三栏做稳，已经比增加一个新面板更难，也更有价值。")
                ]),
                isUnread: false,
                isStarred: false,
                isLater: false
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000010"),
                feedID: zuoan.id,
                title: "做笔记之前，先把文章读完",
                author: "江南",
                publishedAt: day(-10, hour: 9, minute: 40),
                excerpt: "边读边记很有成就感，可它有时会打断理解本身。先读完，笔记才会开始有自己的判断。",
                blocks: blocks([
                    .paragraph("我曾经非常相信随手划线。读到一句好话就标上，看到一个观点就立刻写成笔记。几天后回看，才发现本子里全是作者的句子，几乎没有我自己的想法。"),
                    .paragraph("后来我改了一个很小的习惯：第一次读时尽量不记。若有特别想留的话，只做最轻的标记。等整篇读完，再决定哪些值得留下，以及我为什么要留下它们。"),
                    .paragraph("这个顺序让笔记变少了，也让笔记变得更有用。阅读工具如果过早把「写」推到「读」前面，就会把读者训练成摘录员。")
                ]),
                isUnread: true,
                isStarred: false,
                isLater: false
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000011"),
                feedID: jiemian.id,
                title: "订阅，而不是刷",
                author: "穆青",
                publishedAt: day(-13, hour: 18, minute: 6),
                excerpt: "订阅看起来旧，但它仍然是少数能让你看清信息来源的办法。",
                blocks: blocks([
                    .paragraph("刷的本质是把选择交给下一个自动出现的条目。订阅的本质是你先承认某些来源值得长期查看，再在一个有边界的列表里决定今天读什么。"),
                    .paragraph("后者更慢，也更需要维护。你得不时退订已经不再需要的源，给还想看的源分组。可一旦维护好，每天打开窗口时会轻松很多：不必和整个互联网面面相觑，只要面对一份自己选过的清单。")
                ]),
                isUnread: false,
                isStarred: false,
                isLater: false
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000012"),
                feedID: gcores.id,
                title: "把视频当成文章来读，是一种什么样的体验",
                author: "田夏",
                publishedAt: day(-17, hour: 20, minute: 15),
                excerpt: "有些视频值得被暂停、对照和引用。那时候，字幕就不再只是辅助，而会变成正文。",
                blocks: blocks([
                    .cover(MockCover(caption: "当画面被暂时放下，时间轴上的句子会变成可以回看的文本。", symbolName: "text.bubble", colorRed: 0.28, colorGreen: 0.33, colorBlue: 0.40)),
                    .paragraph("不是所有视频都适合被「读」。有些内容依赖节奏和画面，做成文字只会变干。但也有不少谈话、讲解和访问，信息其实主要在句子里。对这类内容，能够按时间对照原文和译文，会比只能按下播放键更有帮助。"),
                    .paragraph("这不是让阅读器变成另一款视频网站。视频仍然在原来的地方播放，阅读器负责保存文本、时间位置，以及你稍后想引用的话。这件事可以很克制，也可以做得很吵。差别在于，文本是不是仍然占据中心。"),
                    .paragraph("在那之前，先把文章读好。如果连一篇图文都读得不舒服，就不必急着把视频也搬进来。")
                ]),
                isUnread: true,
                isStarred: false,
                isLater: true
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000013"),
                feedID: shaoshupai.id,
                title: "快捷键是给每天都要用的人准备的",
                author: "丁一",
                publishedAt: day(-22, hour: 8, minute: 55),
                excerpt: "鼠标可以完成全部操作，可当阅读成为每天的习惯，手不必离开键盘会轻松得多。",
                blocks: blocks([
                    .paragraph("偶尔打开一次的软件，不必强调快捷键。天天打开的软件则相反。上下移动、标记已读、加入收藏、回到今天，这些动作如果每次都要瞄准一个小图标，时间会在不经意间被耗掉。"),
                    .paragraph("好的快捷键应当靠近系统习惯，而不是强迫你背一套全新的字母表。命令加逗号打开设置，命令加一到六个数字切换常用列表，这类约定一旦学会，就会变成肌肉记忆。"),
                    .paragraph("当然，快捷键永远不该成为唯一的用法。它们是加速器，不是门槛。")
                ]),
                isUnread: false,
                isStarred: false,
                isLater: false
            ),
            Article(
                id: id("bbbbbbbb-0001-4000-8000-000000000014"),
                feedID: shejishi.id,
                title: "系统原生并不等于没有设计",
                author: "宋临",
                publishedAt: day(-28, hour: 15, minute: 27),
                excerpt: "跟随系统不是偷懒，而是把自己放进用户已经熟悉的那套语言里，再在少数地方做出辨识度。",
                blocks: blocks([
                    .paragraph("有人把原生界面理解成完全不做决定：系统给什么，就用什么。结果往往是一份能用、但没有记忆点的界面。也有人刚好相反，为了显得与众不同，把标题栏、按钮和字体全部换成自己的。"),
                    .paragraph("更稳妥的路在中间。布局、材质、选中态和菜单跟随系统，让人一看就知道该怎么用；品牌只出现在非常有限的位置，比如一枚小标记，或一枚图标里的颜色。这样既有辨识度，又不会和系统抢戏。"),
                    .paragraph("阅读器尤其适合这条路。它要陪伴很长时间，应当像一件合用的工具，而不是一场需要不断重新认识的视觉表演。")
                ]),
                isUnread: false,
                isStarred: true,
                isLater: false
            )
        ]
    }
}
