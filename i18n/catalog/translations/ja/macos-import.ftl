macos.about.apublicbenefitcorporationyourdatais = public benefit corporation（公益の実現を目的に定めた、米国コロラド州の会社形態）です。法的拘束力のある誓約により、所有者のデータが販売されることは決してありません。

macos.about.bysolpbc.mark = 提供: { $company }

macos.about.copied = コピーしました

macos.about.displayaged = { $line } · 最後に確認: { $age }

macos.about.displayappname = macos用のsolstoneアプリ

macos.about.displayjournalname = ジャーナル

macos.about.displayunknown = { $name }のバージョン不明

macos.about.displayversion = { $name } { $version }

macos.about.solstone = solstone

macos.about.solstoneapp = solstone.app

macos.about.sourcecodeongithub = githubにあるソースコード

macos.aboutpresentation.journalversionunknown = ジャーナルのバージョン不明

macos.agents.automationwarning = 自分で入力するセッションにだけ使ってください。ここで別のツールが{ $agent }を動かしたりラップしたりしている場合は、使わないでください。自動の入力は、自分の入力と同じに見えるためです。

macos.agents.checking = セッションを確認しています…

macos.agents.checkingdetail = { $agent }のセッションを確認しています…

macos.agents.choicehelper = 「オンのままにする」では、既存の履歴がジャーナルに入り、新しいセッションのためにソースはオンのままになります。「1回だけインポート」では、既存の履歴を1回取り込み、ソースはオフのままです。

macos.agents.claudecode.takesin = solstoneアプリは、Claude Codeで入力した内容をその前の返答と一緒に受け取り、セッションで30分間やり取りがないと、そのセッションの最後の返答も受け取ります。そのすべてがジャーナルに入ります。ツールの出力と、非対話型またはSDKのセッションは含めません。Claude Codeに残っている会話履歴より古いプロンプトは、返答なしで届きます。

macos.agents.codex.takesin = solstoneアプリは、Codexで入力した内容をその前の返答と一緒に受け取り、セッションで30分間やり取りがないと、そのセッションの最後の返答も受け取ります。そのすべてがジャーナルに入ります。ツールの出力と、非対話型またはSDKのセッションは含めません。

macos.agents.importing = 履歴をインポートしています…

macos.agents.importingdetail = { $agent }の履歴をインポートしています…

macos.agents.importonce = 1回だけインポート

macos.agents.keepon = オンのままにする

macos.agents.paused = solstoneアプリが一時停止中の間、一時停止しています。

macos.agents.staysinjournal = オフにしても、すでにジャーナルにあるものは残ります。

macos.agents.syncpausedsubline = 同期は一時停止中

macos.agents.trouble = { $agent }のセッションで問題が発生しました。{ $agent }のセッションログを読み取れること、ジャーナルに接続できて最新の状態であることを確認して、もう一度お試しください。

macos.agents.troublesub = 完了できませんでした

macos.agents.turnoff = オフにする

macos.agents.waiting = { $count ->
   *[other] { $display }件が同期待ち
}

macos.app.allgoodonsyncedto = すべて正常 · オン、{ $journalslot }に同期済み

macos.app.cantreachyourjournalrightnow = 現在ジャーナルに接続できません

macos.app.cantsyncovertheinternetyet = まだインターネット経由では同期できません

macos.app.catchingupcount = { $count ->
   *[other] 遅れを取り戻しています · 区間{ $count }個中{ $checked }個
}

macos.app.catchingupretryinganupload = 遅れを取り戻しています · アップロードを再試行中

macos.app.catchingupsendingthelatest = 遅れを取り戻しています · 最新の分を送信中

macos.app.connectionunavailable = 接続は利用できません

macos.app.couldntaddthistoyourjournal = これをジャーナルに追加できませんでした

macos.app.couldntsetup = { $value }: セットアップできませんでした（{ $reason }）

macos.app.couldntunderstandyourjournal = ジャーナルの応答を理解できませんでした

macos.app.dago = { $value }日前

macos.app.finishsettingupinthejournalapp = journalアプリでセットアップを完了してください。準備ができると、ここにジャーナルが表示されます

macos.app.firstlastrepeat = { $value } · 最初: { $value2 } · 最後: { $value3 } · 繰り返し: { $value4 }

macos.app.hago = { $value }時間前

macos.app.invalidjournaladdress = ジャーナルのアドレスが無効です

macos.app.journalappbuildistoooldfor = journalアプリのビルドが古すぎるため、ディスク上のジャーナルを見つけられません

macos.app.journalconnectionerror = ジャーナルの接続エラー

macos.app.journalhealthyonthismac = このmacのジャーナルは正常です

macos.app.mago = { $value }分前

macos.app.minago.native = { $value0 }分前{ $slot0 }

macos.app.noacquireravailable = 利用できるコピーの取得元プログラムがありません

macos.app.nothingtoaddyet = まだ追加するものはありません

macos.app.openjournalsettings = ジャーナルの設定を開く

macos.app.openyourjournalpaneltoconnectthis = ジャーナルパネルを開いて、このmacをもう一度接続してください

macos.app.pageshuman = solstoneは一時停止中

macos.app.pairedbutthelocalconnectioncouldnt = ペアリング済みですが、ローカル接続を開始できませんでした

macos.app.pairedbutthismaccouldntread = ペアリング済みですが、このmacがペアリング情報を読み取れませんでした

macos.app.pairinglinkismalformed = ペアリングリンクの形式が正しくありません

macos.app.pairingmismatch = これは、ペアリングしたジャーナルと一致しません

macos.app.pairingwasrevokedpairagaintoreconnect = ペアリングが取り消されました。再接続するには、もう一度ペアリングしてください。

macos.app.ready = { $value }: 準備完了

macos.app.relinkinjournalsettingstoresume = 同期を再開するには、ジャーナルの設定でもう一度リンクしてください。

macos.app.repairedatlaunch = { $value }: 起動時に修復済み

macos.app.segmentkeptonthismac.native.plural = { $count ->
   *[other] 区間を{ $count }個、このmacに残しています
}

macos.app.segmentsonthismac = このmacにある区間

macos.app.settings = 設定… · { $value }

macos.app.settingschangedstartingover = 設定が変わったので、最初からやり直しています

macos.app.settingslastdeliverynotlinked = ジャーナルはリンクされていません

macos.app.setupconnectingtoyourjournal = ジャーナルに接続しています…

macos.app.setupvalue = { $brandnames }: 準備完了

macos.app.solstoneispaused = solstoneは一時停止中です

macos.app.solstonejournallinkneedsattention = solstone · ジャーナルとのリンクの確認が必要です

macos.app.synccheckcomplete = 同期の確認が完了しました

macos.app.synchasntcheckedyet = 同期の確認はまだ行っていません

macos.app.syncingtoyourjournal = ジャーナルに同期しています

macos.app.syncingtoyourjournal2 = ジャーナルに同期しています…

macos.app.syncpaused = 同期は一時停止中

macos.app.thispairinglinkcontainsanaddressthat = このペアリングリンクには、直接ペアリングに使えないアドレスが含まれています。ジャーナルで新しいリンクを取得して、もう一度お試しください。

macos.app.waitingforaconnection = 接続を待っています

macos.app.waitingforadirectnetworkrouteor = 直接つながるネットワーク経路か、リレー接続を待っています

macos.app.waitingtoretry = 再試行を待っています

macos.app.yourjournalcouldntread = ジャーナルが{ $value }の分を読み取れませんでした

macos.app.yourjournalisnttakingthisin = ジャーナルがこれを受け取っていません

macos.app.yourjournalneedsanewlink = ジャーナルの新しいリンクが必要です

macos.app.yourjournalrefusedthissync = ジャーナルがこの同期を拒否しました。

macos.dashboardlock.browser = ブラウザで開いたページは、ジャーナルのPINも設定した場合にのみロックされます。

macos.dashboardlock.disable = このmacでダッシュボードのロックをオフにする

macos.dashboardlock.enable = このmacでダッシュボードのロックをオンにする

macos.dashboardlock.heading = ダッシュボードのロック

macos.dashboardlock.locked = ジャーナルのダッシュボードはロックされています

macos.dashboardlock.note = このmacのsolstoneアプリのジャーナルウィンドウで、オンになっています。Touch ID、apple watch、またはmacのパスワードを使います。ブラウザで開いたページは、ジャーナルのPINも設定した場合にのみロックされます。

macos.dashboardlock.note.notouchid = このmacのsolstoneアプリのジャーナルウィンドウで、オンになっています。macのパスワードを使います。ブラウザで開いたページは、ジャーナルのPINも設定した場合にのみロックされます。

macos.dashboardlock.password = macのパスワードでロックを解除

macos.dashboardlock.paused = ダッシュボードのロックはオンですが、現在このmacにはログインパスワードがないため、このアプリはダッシュボードをロックできません。ジャーナルのPINを設定してある場合は、引き続きPINでロックされます。システム設定でパスワードを設定するか、ここでダッシュボードのロックをオフにしてください。

macos.dashboardlock.retry = ロックの解除が完了しませんでした。もう一度お試しください。

macos.dashboardlock.settings = デバイスの設定を開く

macos.dashboardlock.setup = ここでデバイスのロック解除を使うには、システム設定でmacのパスワードを設定してください。ジャーナルの設定で、ジャーナルのPINを設定することもできます。

macos.dashboardlock.togglefailed = ダッシュボードのロックを変更できませんでした。もう一度お試しください。

macos.dashboardlock.touch = Touch IDかmacのパスワードでロックを解除

macos.dashboardlock.turnoff = ダッシュボードのロックをオフにする

macos.dashboardlock.unavailable = デバイスのロック解除は利用できません。もう一度試すか、システム設定を開いてください。

macos.dashboardlock.unlock = ジャーナルのダッシュボードのロックを解除

macos.deck.discovery.eyebrow = このmacで見つかりました

macos.deck.discovery.obsidian.many.plural = { $count ->
   *[other] { $count }個の保管庫（Vault）をジャーナルに追加する準備ができました。
}

macos.deck.discovery.obsidian.one = { $vault }をジャーナルに追加する準備ができました。

macos.deck.discovery.turnon = オンにする

macos.deck.quiet.a11y.collapse = バックグラウンドで実行中のソースを非表示にします

macos.deck.quiet.a11y.collapse.background = バックグラウンドのソースを非表示にします

macos.deck.quiet.a11y.expand = バックグラウンドで実行中のソースを表示します

macos.deck.quiet.a11y.expand.background = バックグラウンドのソースを表示します

macos.deck.quiet.heading = { $count ->
   *[other] バックグラウンドで実行中（{ $count }）
}

macos.deck.quiet.heading.background = { $count ->
   *[other] バックグラウンド（{ $count }）
}

macos.deck.tile.a11y.hint = このタイルを開きます

macos.deck.tile.a11y.kind = タイル

macos.deck.tile.a11y.moved = { $count }個中{ $position }番目に移動しました

macos.deck.tile.menu.earlier = 前へ移動

macos.deck.tile.menu.later = 後ろへ移動

macos.deck.tile.menu.unpin = ホームから外す

macos.deck.tile.offline = 接続すると開きます

macos.deck.tile.origin.agent = 作成元: { $agent }

macos.deck.tile.origin.file = ファイルから追加

macos.deck.tile.origin.record = @{ $handle }より

macos.deck.tile.origin.record.nohandle = 公開タイル

macos.deck.unpinfailed = このタイルを外せませんでした。もう一度お試しください。

macos.desktop.shared.about.opensourcelocalfirst = オープンソースで、ローカルファーストです。

macos.desktop.shared.about.pendingsettingstab = ジャーナル

macos.desktop.shared.about.setupwelcomebody1 = 共有したものをsolstoneアプリが受け取り、そのすべてがジャーナルに入ります。

macos.desktop.shared.about.textcontent = コピー

macos.desktop.shared.about.textcontent2 = コピーできませんでした。テキストを選択してコピーしてください。

macos.desktop.shared.app.aboutsolstone = solstoneについて

macos.desktop.shared.app.emptytext = まだありません

macos.desktop.shared.app.justnow = たった今

macos.desktop.shared.app.microphonemodeoff = オフ

macos.desktop.shared.app.notpaired = 未ペアリング

macos.desktop.shared.app.offlinetitle = ジャーナルに接続できません

macos.desktop.shared.app.settingsdiagnosticson = オン

macos.desktop.shared.app.sourcestitle = ソース

macos.desktop.shared.copy.checkagain = もう一度確認

macos.desktop.shared.copy.choosedevice = デバイスを選択

macos.desktop.shared.copy.decidingtitle = 選択を保存しています

macos.desktop.shared.copy.decisionrefusedbody = ジャーナルがこの選択を適用できませんでした。現在の接続は引き続き使えます。

macos.desktop.shared.copy.decisionrefusedtitle = 選択の確認が必要です

macos.desktop.shared.copy.decisionunknownbody = ジャーナルはまだ結果を確認していません。

macos.desktop.shared.copy.decisionunknowntitle = 選択を確認しています

macos.desktop.shared.copy.deferchoice = 今はしない

macos.desktop.shared.copy.journalmarkconfirmbutton = はい、自分のジャーナルです

macos.desktop.shared.copy.journalmarkconfirmquestion = ジャーナルと一致していますか？

macos.desktop.shared.copy.journalmarkmismatchbutton = 一致しません

macos.desktop.shared.copy.journalmarkunverifiedcancelbutton = ペアリングをキャンセル

macos.desktop.shared.copy.journalmarkunverifiedcontinuebutton = それでも続ける

macos.desktop.shared.copy.journalmarkunverifiedtitle = 確認できませんでした

macos.desktop.shared.copy.keepboth = 両方残す

macos.desktop.shared.copy.listunavailablebody = ジャーナルのデバイスを読み込めませんでした。ジャーナルに接続できるときに、もう一度お試しください。

macos.desktop.shared.copy.listunavailabletitle = デバイスは利用できません

macos.desktop.shared.copy.menubarbrowsersnoneconnected = ブラウザ · 現在の接続なし

macos.desktop.shared.copy.menubarbrowsersoff = ブラウザ · オフ

macos.desktop.shared.copy.offlinebody = 送信待ちのものはこのデバイスに残ります。ジャーナルに接続できるときに、もう一度お試しください。

macos.desktop.shared.copy.pickerempty = ほかにペアリング済みのデバイスはありません

macos.desktop.shared.copy.replaceconfirmbody = このデバイスが、選択したデバイスの名前と、ジャーナル内の履歴を引き継ぎます。選択したデバイスはジャーナルにアクセスできなくなります。

macos.desktop.shared.copy.replaceconfirmtitle.argument = 「{ $selecteddevicelabel }」を置き換えますか？

macos.desktop.shared.copy.replaceconfirmtitlefallback = 選択したデバイスを置き換えますか？

macos.desktop.shared.copy.replacedevice = デバイスを置き換える

macos.desktop.shared.copy.replaceofferbody = 両方残すことも、このデバイスで置き換えるデバイスを選ぶこともできます。

macos.desktop.shared.copy.replaceoffertitle = お使いのデバイスのどれかを、これに置き換えますか？

macos.desktop.shared.copy.settingsjournalopen = ジャーナルを開く

macos.desktop.shared.copy.settingslogexportsave = コピーを保存…

macos.desktop.shared.copy.settingslogexporttitle = 最近のログ

macos.desktop.shared.copy.settingstabattentiona11y = 確認が必要です

macos.desktop.shared.copy.settingstabupdatesdonea11y = solstoneは最新の状態です

macos.desktop.shared.copy.setupapplabel = solstoneアプリ

macos.desktop.shared.copy.setupback = 戻る

macos.desktop.shared.copy.setupconnectedtoyourjournal = ジャーナルに接続済み

macos.desktop.shared.copy.setupcontinue = 続ける

macos.desktop.shared.copy.setupjournalcardheading = ジャーナル

macos.desktop.shared.copy.setupmicrophoneheadline = 会話を共有

macos.desktop.shared.copy.setupopenyourjournal = ジャーナルを開く

macos.desktop.shared.copy.setupscreenframecaption = 少し前の画面

macos.desktop.shared.copy.setupwelcomebody2 = ジャーナルはいつも非公開で、自分だけのものです。

macos.desktop.shared.copy.setupwindowtitle = solstoneのセットアップ

macos.desktop.shared.copy.sourcesbrowserconnectednow = 現在接続中

macos.desktop.shared.copy.sourcesbrowserdiscard = ジャーナルに入らないページを破棄

macos.desktop.shared.copy.sourcesbrowserdiscardcommit = ページを破棄

macos.desktop.shared.copy.sourcesbrowserdiscardconfirm = ジャーナルに接続していてもジャーナルに入らないブラウザのページは、このデバイスから削除されます。

macos.desktop.shared.copy.sourcesbrowserheld = 現在、ブラウザの新しいページは受け取っていません。

macos.desktop.shared.copy.sourcesbrowserpages = ブラウザのページ

macos.desktop.shared.copy.storageunavailablebody = このデバイスは保存済みの接続を読み取れませんでした。送信待ちのものは削除されていません。

macos.desktop.shared.copy.storageunavailabletitle = 保存済みの接続は利用できません

macos.desktop.shared.copy.targetmissingbody = そのデバイスは、もうジャーナルの一覧にありません。別のデバイスを選ぶか、両方残してください。

macos.desktop.shared.copy.targetmissingtitle = デバイスはもう利用できません

macos.desktop.shared.copy.technicaldetails = 技術的な詳細

macos.desktop.shared.copy.tryagain = 再試行

macos.desktop.shared.settings.add = 追加

macos.desktop.shared.settings.alignitems = 開始

macos.desktop.shared.settings.excludedapps = 除外するアプリ

macos.desktop.shared.settings.gethelp = ヘルプを見る

macos.desktop.shared.settings.help = ヘルプ

macos.desktop.shared.settings.reportaproblem = 問題を報告

macos.desktop.shared.settings.severity = OK

macos.desktop.shared.settings.textcontent = 再試行

macos.desktop.shared.settings.updates = アップデート

macos.desktop.shared.settings.windowtitles = ウィンドウのタイトル

macos.desktop.shared.setup.cancel = キャンセル

macos.desktop.shared.setup.pair = ペアリング

macos.desktop.shared.setup.startatlogin = ログイン時に開く

macos.desktop.shared.setup.wizardpausefailure = 一時停止

macos.desktop.shared.setup.wizardpausefailure2 = 再開

macos.desktop.shared.updates.automaticupdates = 自動アップデート

macos.desktop.shared.updates.checkforupdatesautomatically = アップデートを自動で確認

macos.desktop.shared.updates.checknow = 今すぐ確認

macos.desktop.shared.updates.dismiss = 閉じる

macos.desktop.shared.updates.download = ダウンロード

macos.desktop.shared.updates.downloadupdatesinthebackground = アップデートをバックグラウンドでダウンロード

macos.desktop.shared.updates.everyday = 毎日

macos.desktop.shared.updates.everymonth = 毎月

macos.desktop.shared.updates.everyweek = 毎週

macos.desktop.shared.updates.howoften = 頻度

macos.desktop.shared.updates.nevercheckedforupdates = アップデートはまだ確認していません

macos.desktop.shared.updates.textcontent = 全文をオンラインで読む

macos.desktop.shared.updates.whatsnew = 新機能

macos.desktopactivitysource.activitycouldntbesavedcheckfreespaceonthismac = アクティビティを保存できませんでした。このmacの空き容量を確認してください。

macos.desktopactivitysource.activityisoff = アクティビティはオフです

macos.desktopactivitysource.activityison = アクティビティはオンです

macos.desktopactivitysource.activityispaused = アクティビティは一時停止中です

macos.desktopglance.connected = 接続済み ·{ $slot0 }{ $value0 }

macos.desktopglance.connectedallcaughtup = 接続済み · すべて最新です

macos.desktopimportpage.addspdfsaudioimagesandtextyouchoosehereordrop = ここで選んだファイル、またはこのウィンドウにドロップしたファイルを追加します。ジャーナルが種類を判別します。

macos.desktopimportpage.allimporthistory = ジャーナルのすべてのインポート履歴

macos.desktopimportpage.applenotes.button = メモ（Apple）からインポート

macos.desktopimportpage.applenotes.checkagain = すべてのメモをもう一度確認

macos.desktopimportpage.applenotes.degraded.plural = { $count ->
   *[other] メモ{ $count }件を、プレーンテキストとして読み取りました。
}

macos.desktopimportpage.applenotes.empty = メモ（Apple）にメモは見つかりませんでした。

macos.desktopimportpage.applenotes.heading = メモ（Apple）

macos.desktopimportpage.applenotes.lockedskipped.plural = { $count ->
   *[other] ロックされたメモ{ $count }件を除外しました。
}

macos.desktopimportpage.applenotes.onlylocked = メモ（Apple）で見つかったのは、ロックされたメモだけでした。

macos.desktopimportpage.applenotes.opensettings = オートメーションの設定を開く

macos.desktopimportpage.applenotes.packaging = ジャーナルに入れるメモを準備しています…

macos.desktopimportpage.applenotes.permissiondenied = システム設定で、solstoneアプリにメモ（Apple）の読み取りを許可してから、もう一度お試しください。

macos.desktopimportpage.applenotes.preparefailed = メモ（Apple）のインポートを準備できませんでした。もう一度お試しください。

macos.desktopimportpage.applenotes.readfailed = メモ（Apple）を読み取れませんでした。このmacでメモ（Apple）を開いて、もう一度お試しください。

macos.desktopimportpage.applenotes.reading = メモ（Apple）を読み取っています…

macos.desktopimportpage.applenotes.readingcount = メモ（Apple）を読み取っています（{ $total }件中{ $done }件）…

macos.desktopimportpage.applenotes.subtitle = このmacのメモ（Apple）から、メモと本文内の画像をジャーナルに取り込みます。ロックされたメモ、PDF、チェックマーク、音声の文字起こしは含めません。

macos.desktopimportpage.applenotes.uptodate = 前回のインポートから変更はありません。

macos.desktopimportpage.cancelitem = { $name }をキャンセル

macos.desktopimportpage.checkingcompletefile = ファイル全体を確認しています

macos.desktopimportpage.checkingfile = ファイルを確認しています

macos.desktopimportpage.checkingyourjournal = ジャーナルを確認しています。

macos.desktopimportpage.choosefiles = ファイルを選択…

macos.desktopimportpage.couldntreadimportsonthisdevicenothinghasbeenr = このデバイスのインポートを読み込めませんでした。何も削除されていません。もう一度試して、読み込み直してください。

macos.desktopimportpage.discovery.a11ydismiss = { $name }を無視

macos.desktopimportpage.discovery.a11yimport = { $name }をインポート

macos.desktopimportpage.discovery.a11yimportblogger = { $name }からBloggerをインポート

macos.desktopimportpage.discovery.a11yimportkeep = { $name }からGoogle Keepをインポート

macos.desktopimportpage.discovery.a11yimportkeepblogger = { $name }からGoogle KeepとBloggerをインポート

macos.desktopimportpage.discovery.a11yrecover = { $name }を再表示

macos.desktopimportpage.discovery.a11yreveal = { $name }をFinderに表示

macos.desktopimportpage.discovery.actioncancel = キャンセル

macos.desktopimportpage.discovery.actioncheckagain = もう一度確認

macos.desktopimportpage.discovery.actioncheckanother = 別のフォルダを確認…

macos.desktopimportpage.discovery.actioncheckdefault = { $folder }を確認

macos.desktopimportpage.discovery.actionchecknow = 今すぐ確認

macos.desktopimportpage.discovery.actionchooseanother = 別のフォルダを選択…

macos.desktopimportpage.discovery.actionchoosefolder = フォルダを選択…

macos.desktopimportpage.discovery.actionchooselocal = ローカルフォルダを選択…

macos.desktopimportpage.discovery.actionclose = 結果を閉じる

macos.desktopimportpage.discovery.actiondismiss = 無視

macos.desktopimportpage.discovery.actionerror = このステップを完了できませんでした。もう一度お試しください。

macos.desktopimportpage.discovery.actionimport = インポート…

macos.desktopimportpage.discovery.actionimportblogger = Bloggerをインポート…

macos.desktopimportpage.discovery.actionimportkeep = Google Keepをインポート…

macos.desktopimportpage.discovery.actionimportkeepblogger = Google KeepとBloggerをインポート…

macos.desktopimportpage.discovery.actionopensystemsettings = システム設定を開く

macos.desktopimportpage.discovery.actionreveal = Finderに表示

macos.desktopimportpage.discovery.actionshowagain = 再表示

macos.desktopimportpage.discovery.actionswitchrepeat = 繰り返しの確認を{ $folder }に切り替える

macos.desktopimportpage.discovery.actiontryagain = 再試行

macos.desktopimportpage.discovery.actionturnoff = オフにする

macos.desktopimportpage.discovery.alldismissed = この確認で見つかった候補は、すべて無視しました。

macos.desktopimportpage.discovery.cancelled = 確認をキャンセルしました。

macos.desktopimportpage.discovery.checkedheader = { $folder }を確認済み · { $when }

macos.desktopimportpage.discovery.checkingdetail = ファイル名と、ローカルのZIPのファイル一覧を読み取っています。

macos.desktopimportpage.discovery.checkingfolder = { $folder }を確認しています…

macos.desktopimportpage.discovery.confirmbtnentire = ファイル全体をインポート

macos.desktopimportpage.discovery.confirmbtnfile = ファイルをインポート

macos.desktopimportpage.discovery.confirmbtnleave = ここに残す

macos.desktopimportpage.discovery.confirmbtnpackage = パッケージ化してインポート

macos.desktopimportpage.discovery.confirmbtnsendentire = ファイル全体を送信

macos.desktopimportpage.discovery.confirmdestination = 取り込み先

macos.desktopimportpage.discovery.confirmhealthsized = { $size }のファイル全体が、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを1時間保管するため、何かを追加する前にプレビューして確認できます。実行が終わると、ジャーナルはアップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmhealthunsized = ファイル全体が、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを1時間保管するため、何かを追加する前にプレビューして確認できます。実行が終わると、ジャーナルはアップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmmacjournalfolder = このmacが、このフォルダにある項目、写真、音声を1つのエクスポートにまとめ、インポート処理のためにジャーナルに送ります。必要に応じて写真を変換します。ジャーナルはエクスポートを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmmacjournalzipsized = このmacが、この{ $size }のファイルにある項目、写真、音声を1つのエクスポートにまとめ、インポート処理のためにジャーナルに送ります。必要に応じて写真を変換します。Appleのジャーナルアプリのエクスポートでない場合、またはまとめられない場合は、ジャーナルには何も送られません。ジャーナルはエクスポートを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmmacjournalzipunsized = このmacが、このファイルにある項目、写真、音声を1つのエクスポートにまとめ、インポート処理のためにジャーナルに送ります。必要に応じて写真を変換します。Appleのジャーナルアプリのエクスポートでない場合、またはまとめられない場合は、ジャーナルには何も送られません。ジャーナルはエクスポートを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmmixedbloggersized = このインポートで取り込むのはBloggerのみですが、{ $size }のファイル全体が、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmmixedbloggerunsized = このインポートで取り込むのはBloggerのみですが、ファイル全体が、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmmixedgeminisized = このインポートで取り込むのはGeminiのアクティビティのみですが、{ $size }のファイル全体が、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。ただし、ジャーナルでGeminiの「元のファイルを残す」がオンの場合は削除しません。

macos.desktopimportpage.discovery.confirmmixedgeminiunsized = このインポートで取り込むのはGeminiのアクティビティのみですが、ファイル全体が、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。ただし、ジャーナルでGeminiの「元のファイルを残す」がオンの場合は削除しません。

macos.desktopimportpage.discovery.confirmmixedkeepbloggersized = このインポートで取り込むのはGoogle KeepとBloggerのみですが、{ $size }のファイル全体が、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmmixedkeepbloggerunsized = このインポートで取り込むのはGoogle KeepとBloggerのみですが、ファイル全体が、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmmixedkeepsized = このインポートで取り込むのはGoogle Keepのみですが、{ $size }のファイル全体が、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmmixedkeepunsized = このインポートで取り込むのはGoogle Keepのみですが、ファイル全体が、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmregularautoremovesized = この{ $size }のファイルは、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmregularautoremoveunsized = このファイルは、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmregularkeepablesized = この{ $size }のファイルは、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。ただし、ジャーナルでこの形式の「元のファイルを残す」がオンの場合は削除しません。

macos.desktopimportpage.discovery.confirmregularkeepableunsized = このファイルは、インポート処理のためにジャーナルに送られます。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。ただし、ジャーナルでこの形式の「元のファイルを残す」がオンの場合は削除しません。

macos.desktopimportpage.discovery.confirmwithphotosbloggersized = Google フォトも含む{ $size }のファイル全体が、インポート処理のためにジャーナルに送られます。このインポートで取り込むのはBloggerのみで、Google フォトは取り込みません。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmwithphotosbloggerunsized = Google フォトも含むファイル全体が、インポート処理のためにジャーナルに送られます。このインポートで取り込むのはBloggerのみで、Google フォトは取り込みません。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmwithphotoskeepbloggersized = Google フォトも含む{ $size }のファイル全体が、インポート処理のためにジャーナルに送られます。このインポートで取り込むのはGoogle KeepとBloggerのみで、Google フォトは取り込みません。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmwithphotoskeepbloggerunsized = Google フォトも含むファイル全体が、インポート処理のためにジャーナルに送られます。このインポートで取り込むのはGoogle KeepとBloggerのみで、Google フォトは取り込みません。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmwithphotoskeepsized = Google フォトも含む{ $size }のファイル全体が、インポート処理のためにジャーナルに送られます。このインポートで取り込むのはGoogle Keepのみで、Google フォトは取り込みません。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.confirmwithphotoskeepunsized = Google フォトも含むファイル全体が、インポート処理のためにジャーナルに送られます。このインポートで取り込むのはGoogle Keepのみで、Google フォトは取り込みません。ジャーナルはファイルを確認し、インポートが完了すると、アップロードしたコピーを自動で削除します。

macos.desktopimportpage.discovery.defermark = エクスポートを確認する前に、ジャーナルのしるしを確認してください。手動でファイルを選ぶことはできます。

macos.desktopimportpage.discovery.deferoffline = 現在ジャーナルに接続できないため、ジャーナルがどのエクスポート形式に対応しているかを、このアプリは確認できません。手動でファイルを選ぶか、接続してからもう一度お試しください。

macos.desktopimportpage.discovery.deferunpaired = ここでエクスポートを見つけるには、ジャーナルを接続してください。どの形式に対応しているかは、ジャーナルがこのアプリに伝えます。手動でファイルを選ぶことはできます。

macos.desktopimportpage.discovery.deferunsupported = ここで対応しているエクスポートを見つけるには、ジャーナルをアップデートしてください。手動でファイルを選ぶことはできます。

macos.desktopimportpage.discovery.detailsb1 = 調べるのは、選んだフォルダの直下にあるファイルと展開済みのAppleのジャーナルアプリのエクスポートフォルダ（AppleJournalEntries）、およびそこにあるローカルのZIPファイル内のファイル一覧だけです。

macos.desktopimportpage.discovery.detailsb2 = 項目の中身を読み取ることも、アーカイブを展開することも、ファイル名、パス、一致した結果をこのコンピューターの外に送信することもありません。

macos.desktopimportpage.discovery.detailsb3 = クラウド上のみのファイル、ダウンロード中のファイル、隠しファイル、リンク、暗号化されたアーカイブまたは読み取れないアーカイブはスキップします。

macos.desktopimportpage.discovery.detailsb4 = 同期中のフォルダとは別のものです。確認をオフにしても、それらのフォルダには影響しません。

macos.desktopimportpage.discovery.detailstoggle = 確認で調べる内容

macos.desktopimportpage.discovery.dismissedtoggle = 無視した候補（{ $count }）

macos.desktopimportpage.discovery.emptyclean = { $folder }には、対応しているエクスポートは見つかりませんでした。

macos.desktopimportpage.discovery.emptypartial = { $folder }には、対応しているエクスポートは見つかりませんでした。ただし、一部の項目は確認できませんでした。

macos.desktopimportpage.discovery.heading = エクスポートの検索

macos.desktopimportpage.discovery.issueaccess = solstoneアプリはこの項目を開けませんでした。フォルダの権限を確認するか、別のフォルダを選択してください。

macos.desktopimportpage.discovery.issuechanged = この項目は、前回の確認のあとに変更されました。更新された詳細を確認して、選び直してください。

macos.desktopimportpage.discovery.issuefailed = この項目のインポートを準備できませんでした。ジャーナルには何も送られていません。

macos.desktopimportpage.discovery.issuegone = その項目は、もう{ $folder }にありません。一覧を更新するには、もう一度確認してください。

macos.desktopimportpage.discovery.issueunavailable = このインポートについて、ジャーナルを確認できませんでした。ジャーナルとの接続を確認して、もう一度お試しください。

macos.desktopimportpage.discovery.kindblogger = Bloggerのエクスポートの可能性

macos.desktopimportpage.discovery.kindchat = チャットのエクスポートの可能性

macos.desktopimportpage.discovery.kindenex = Evernoteのエクスポートの可能性

macos.desktopimportpage.discovery.kindgemini = Geminiのアクティビティのエクスポートの可能性

macos.desktopimportpage.discovery.kindhealth = Apple Healthのエクスポートの可能性

macos.desktopimportpage.discovery.kindjournal = Appleのジャーナルアプリのエクスポートの可能性

macos.desktopimportpage.discovery.kindkeep = Google Keepのエクスポートの可能性

macos.desktopimportpage.discovery.kindkeepblogger = Google KeepとBloggerのエクスポートの可能性

macos.desktopimportpage.discovery.macjournalpair = ここで、フォルダとZIPの両方が見つかりました。インポートするものを1つ選んでください。solstoneアプリは、中身が同じかどうかを判別できません。

macos.desktopimportpage.discovery.metasized = { $folder } · { $size } · { $date }

macos.desktopimportpage.discovery.metaunsized = { $folder } · { $date }

macos.desktopimportpage.discovery.mixedcaveatgemini = 混在ZIP · これを選ぶと、インポート処理のためにファイル全体がジャーナルに送られます。完了すると、ジャーナルはアップロードしたコピーを削除します。ただし、Geminiの「元のファイルを残す」がオンの場合は削除しません。

macos.desktopimportpage.discovery.mixedcaveatphotosdualblogger = 写真のスキャンは、ファイル全体をコピーせずに元の場所のまま行い、思い出に残る写真だけが入ります。Bloggerをインポートする場合は、Google フォトも含むファイル全体が、インポート処理のためにジャーナルに送られ、入るのはBloggerだけです。

macos.desktopimportpage.discovery.mixedcaveatphotosdualkeep = 写真のスキャンは、ファイル全体をコピーせずに元の場所のまま行い、思い出に残る写真だけが入ります。Google Keepをインポートする場合は、Google フォトも含むファイル全体が、インポート処理のためにジャーナルに送られ、入るのはGoogle Keepだけです。

macos.desktopimportpage.discovery.mixedcaveatphotosdualkeepblogger = 写真のスキャンは、ファイル全体をコピーせずに元の場所のまま行い、思い出に残る写真だけが入ります。Google KeepとBloggerをインポートする場合は、Google フォトも含むファイル全体が、インポート処理のためにジャーナルに送られ、入るのはGoogle KeepとBloggerだけです。

macos.desktopimportpage.discovery.mixedcaveatphotosnotesblogger = 混在ZIP · これを選ぶと、Google フォトも含むファイル全体が、インポート処理のためにジャーナルに送られます。このインポートで取り込むのはBloggerのみで、Google フォトは取り込みません。完了すると、ジャーナルはアップロードしたコピーを削除します。

macos.desktopimportpage.discovery.mixedcaveatphotosnoteskeep = 混在ZIP · これを選ぶと、Google フォトも含むファイル全体が、インポート処理のためにジャーナルに送られます。このインポートで取り込むのはGoogle Keepのみで、Google フォトは取り込みません。完了すると、ジャーナルはアップロードしたコピーを削除します。

macos.desktopimportpage.discovery.mixedcaveatphotosnoteskeepblogger = 混在ZIP · これを選ぶと、Google フォトも含むファイル全体が、インポート処理のためにジャーナルに送られます。このインポートで取り込むのはGoogle KeepとBloggerのみで、Google フォトは取り込みません。完了すると、ジャーナルはアップロードしたコピーを削除します。

macos.desktopimportpage.discovery.mixedcaveattakeout = 混在ZIP · これを選ぶと、インポート処理のためにファイル全体がジャーナルに送られます。完了すると、ジャーナルはアップロードしたコピーを削除します。

macos.desktopimportpage.discovery.neverchecked = まだ確認していません

macos.desktopimportpage.discovery.onetimeaccess = solstoneアプリには、{ $folder }へのアクセス権がありません。システム設定 › プライバシーとセキュリティ › ファイルとフォルダでアクセスを許可するか、別のフォルダを選択してください。

macos.desktopimportpage.discovery.onetimecloudbody = このコンピューターにある別のフォルダを試すか、エクスポートファイルを自分で選んでください。

macos.desktopimportpage.discovery.onetimecloudheadline = solstoneアプリは{ $folder }を確認できません

macos.desktopimportpage.discovery.otherheader = 1回だけの確認 · { $folder }

macos.desktopimportpage.discovery.othersubnote = 繰り返しの確認は{ $repeatfolder }のままです。

macos.desktopimportpage.discovery.overlaponetime = { $folder }は、フォルダでも同期しています。ここでのエクスポートの確認はそれとは別で、フォルダでの同期には影響しません。

macos.desktopimportpage.discovery.overlaprepeat = { $folder }は、フォルダでも同期しています。ここでのエクスポートの確認はそれとは別で、オフにしてもフォルダでの同期は続きます。

macos.desktopimportpage.discovery.oversizechip = 大きすぎます

macos.desktopimportpage.discovery.oversizedetailsized = { $size } · このファイルは、インポートの上限の{ $limit }を超えています。サービスが小さめのエクスポートを提供している場合は、代わりにそれをリクエストしてください。

macos.desktopimportpage.discovery.oversizedetailunsized = このファイルは、インポートの上限の{ $limit }を超えています。サービスが小さめのエクスポートを提供している場合は、代わりにそれをリクエストしてください。

macos.desktopimportpage.discovery.pausedaccessbody = 以前の候補は非表示になりました。確認を再開するには、アクセスできる状態に戻すか、別のフォルダを選択してください。

macos.desktopimportpage.discovery.pausedaccessheadline = 確認は一時停止中 · solstoneアプリは{ $folder }にアクセスできません

macos.desktopimportpage.discovery.pausedcloudbody = このコンピューターにある別のフォルダを試すか、{ $folder }からエクスポートファイルを自分で選んでください。

macos.desktopimportpage.discovery.pausedcloudheadline = 確認は一時停止中 · solstoneアプリは{ $folder }を確認できません

macos.desktopimportpage.discovery.reasonblogger = ZIPのファイル一覧が、Bloggerのエクスポートに一致しています。

macos.desktopimportpage.discovery.reasonchat = ZIPのファイル一覧に、conversations.jsonが含まれています。ChatGPTとClaudeのどちらなのかは、ジャーナルが判別します。

macos.desktopimportpage.discovery.reasonenex = .enexファイル。

macos.desktopimportpage.discovery.reasongemini = ZIPのファイル一覧が、Geminiのアクティビティのエクスポートに一致しています。

macos.desktopimportpage.discovery.reasonhealth = ZIPのファイル一覧が、Apple Healthのエクスポートに一致しています。

macos.desktopimportpage.discovery.reasonjournalfolder = フォルダが、Appleのジャーナルアプリのエクスポートの構成に一致しています。

macos.desktopimportpage.discovery.reasonjournalzip = ZIPのファイル一覧が、Appleのジャーナルアプリのエクスポートに一致しています。

macos.desktopimportpage.discovery.reasonkeep = ZIPのファイル一覧が、Google Keepのエクスポートに一致しています。

macos.desktopimportpage.discovery.reasonkeepblogger = ZIPのファイル一覧が、Google KeepとBloggerに一致しています。

macos.desktopimportpage.discovery.reasonmixedblogger = ZIPのファイル一覧がBloggerに一致していて、ほかのファイルも含まれています。

macos.desktopimportpage.discovery.reasonmixedgemini = ZIPのファイル一覧がGeminiのアクティビティに一致していて、ほかのファイルも含まれています。

macos.desktopimportpage.discovery.reasonmixedkeep = ZIPのファイル一覧がGoogle Keepに一致していて、ほかのファイルも含まれています。

macos.desktopimportpage.discovery.reasonmixedkeepblogger = ZIPのファイル一覧がGoogle KeepとBloggerに一致していて、ほかのファイルも含まれています。

macos.desktopimportpage.discovery.reasonphotosblogger = ZIPのファイル一覧が、Google フォトとBloggerに一致しています。

macos.desktopimportpage.discovery.reasonphotoskeep = ZIPのファイル一覧が、Google フォトとGoogle Keepに一致しています。

macos.desktopimportpage.discovery.reasonphotoskeepblogger = ZIPのファイル一覧が、Google フォト、Google Keep、Bloggerに一致しています。

macos.desktopimportpage.discovery.repeatactiveidle = { $folder }を自動で確認しています

macos.desktopimportpage.discovery.repeatmeta = 最終確認: { $when }

macos.desktopimportpage.discovery.repeatmetapartial = 最終確認: { $when } · 一部の項目をスキップ

macos.desktopimportpage.discovery.repeatoptinempty = リクエストしたエクスポートがまだ届いていない場合、solstoneアプリは{ $folder }をもう一度確認できます。確認するのは、アプリの起動時、このmacのスリープ解除時、インポートを開いたとき、アプリの実行中は約15分ごとです。繰り返しの確認では、ここにあるローカルのZIPファイル内のファイル一覧と、展開済みのAppleのジャーナルアプリのエクスポートフォルダも調べ、新しいエクスポートが届くと、インポートに件数を表示します。

macos.desktopimportpage.discovery.repeatoptinenable = { $folder }の確認を続ける

macos.desktopimportpage.discovery.repeatoptinheading = { $folder }の確認を続けますか？

macos.desktopimportpage.discovery.repeatoptinmatches = solstoneアプリは{ $folder }をもう一度確認できます。確認するのは、アプリの起動時、このmacのスリープ解除時、インポートを開いたとき、アプリの実行中は約15分ごとです。繰り返しの確認では、ここにあるローカルのZIPファイル内のファイル一覧と、展開済みのAppleのジャーナルアプリのエクスポートフォルダも調べます。この確認の結果はそのまま残り、あとから届いた新しいエクスポートだけが、インポートに件数で表示されます。

macos.desktopimportpage.discovery.repeatoptinnotnow = 今はしない

macos.desktopimportpage.discovery.scopedefault = ジャーナルがインポートできるエクスポートがないか、{ $folder }を確認します。確認では、ファイル名と、そこにあるローカルのZIPファイル内と展開済みのAppleのジャーナルアプリのエクスポートフォルダ内のファイル一覧を、関係のないZIPファイルも含めて読み取ります。項目の中身は開かれず、項目を選ぶまで何もジャーナルに送られません。

macos.desktopimportpage.discovery.scopemanual = ジャーナルがインポートできるエクスポートがないか確認する、ローカルフォルダを選択してください。確認では、ファイル名と、そこにあるローカルのZIPファイル内と展開済みのAppleのジャーナルアプリのエクスポートフォルダ内のファイル一覧を、関係のないZIPファイルも含めて読み取ります。項目の中身は開かれず、項目を選ぶまで何もジャーナルに送られません。

macos.desktopimportpage.discovery.skippedbody = solstoneアプリは、何も勝手にダウンロードされないように、クラウド上のみのファイルをスキップします。ダウンロード中のファイル、リンク、非表示の項目、暗号化されたZIPファイルまたは読み取れないZIPファイル、一覧の上限を超えるアーカイブもスキップし、非常に大きなフォルダで確認の上限に達した場合は、残りの項目もスキップします。

macos.desktopimportpage.discovery.skippedcounted.plural = { $count ->
   *[other] { $folder }で、確認できなかった{ $count }件をスキップしました。
}

macos.desktopimportpage.discovery.skippedlimit = { $folder }の一部の項目を確認できませんでした。

macos.desktopimportpage.discovery.skippedtoggle = 一部の項目がスキップされた理由

macos.desktopimportpage.discovery.splitgap.plural = { $count ->
   *[other] パート{ $missing }がここになく、パートの総数もわかりません。solstoneアプリは、パートを自動では結合しません。
}

macos.desktopimportpage.discovery.splitguidance = 問題なくインポートするには、必要な製品だけを含む小さめのGoogle Takeoutのエクスポートをリクエストしてください。

macos.desktopimportpage.discovery.splitheading.plural = { $count ->
   *[other] 分割されたエクスポートの可能性 · パートが{ $count }個見つかりました
}

macos.desktopimportpage.discovery.splitunknown.plural = { $count ->
   *[other] ここにあるのはパート{ $parts }だけで、パートの総数はわかりません。solstoneアプリは、パートを自動では結合しません。
}

macos.desktopimportpage.discovery.stopped = { $folder }の確認を停止し、保存されていた候補と、無視した候補の情報を消去しました。すでに選んだインポートには影響しません。

macos.desktopimportpage.discovery.stoppedmacnote = solstoneアプリはこのフォルダの登録を解除しますが、システム設定の「ファイルとフォルダ」は変更しません。

macos.desktopimportpage.discovery.switchbody = { $oldfolder }の確認は停止し、保存されている、無視した候補の情報は消去されます。すでに選んだインポートには影響しません。

macos.desktopimportpage.discovery.switchconfirm = フォルダを切り替える

macos.desktopimportpage.discovery.switchheading = 繰り返しの確認を{ $newfolder }に切り替えますか？

macos.desktopimportpage.discovery.switchkeep = { $oldfolder }のままにする

macos.desktopimportpage.discovery.xdghome = このコンピューターには、個別のダウンロードフォルダが設定されていません。solstoneアプリはホームフォルダ全体を確認しません。代わりに特定のフォルダを選択してください。

macos.desktopimportpage.expired = 期限切れ

macos.desktopimportpage.files = ファイル

macos.desktopimportpage.import = インポート

macos.desktopimportpage.importsneedyou = インポートの確認が必要です

macos.desktopimportpage.importswaitonthisdeviceuntilyouconnectajourna = ジャーナルを接続するまで、インポートはこのデバイスで待機します。

macos.desktopimportpage.importswaituntilyouconfirmyourjournalsmark = ジャーナルのしるしを確認するまで、インポートは待機します。

macos.desktopimportpage.importswaituntilyourjournalisupdated = ジャーナルがアップデートされるまで、インポートは待機します。

macos.desktopimportpage.insufficientspace = ジャーナルの保存先に、この{ $total }のファイルのための空き容量が足りません。そこの空き容量を増やすか、未完了のインポートをキャンセルしてから、もう一度お試しください。

macos.desktopimportpage.integritymismatch = ファイルが完全な状態で届きませんでした。もう一度送信してください。

macos.desktopimportpage.inyourjournal = ジャーナルに届きました。

macos.desktopimportpage.inyourjournalrelative = ジャーナルに届きました · { $relative }

macos.desktopimportpage.itsalreadygonefromthisdevice = すでにこのデバイスにはありません。

macos.desktopimportpage.itsalreadyinyourjournal = すでにジャーナルにあります。

macos.desktopimportpage.itslargerthanyourjournaltakes = ジャーナルが受け取れるサイズを超えています

macos.desktopimportpage.itssendingnowsonothingchanged = 送信中のため、何も変わっていません。

macos.desktopimportpage.journalreview.days.plural = { $count ->
   *[other] { $count }日
}

macos.desktopimportpage.journalreview.detail = ジャーナルにあり、確認を待っています。

macos.desktopimportpage.journalreview.summary = { $days } · { $thoughts }

macos.desktopimportpage.journalreview.thoughts.plural = { $count ->
   *[other] 思考{ $count }回
}

macos.desktopimportpage.moreimports = ほかのインポート

macos.desktopimportpage.moreimportssubline = ジャーナルにあるガイド、オプション、インポート履歴

macos.desktopimportpage.notgoingtoyourjournalrightnoweachonesayswhy = 現在、ジャーナルに送信していません。理由はそれぞれに表示されます。

macos.desktopimportpage.nothingchangeditmayhavemovedoncheckthelist = 何も変わっていません。すでに次の段階へ進んでいる可能性があります。リストを確認してください。

macos.desktopimportpage.nothingwassavedonthisdevice = このデバイスには何も保存されませんでした。

macos.desktopimportpage.nothingyet = まだありません。

macos.desktopimportpage.openimporttoreview = インポートを開き、確認して開始してください。

macos.desktopimportpage.openimporttoseewhy = インポートを開くと、理由を確認できます。

macos.desktopimportpage.openscreenshots = スクリーンショットを開く

macos.desktopimportpage.paused = 一時停止中

macos.desktopimportpage.pauseddetail = { $total }中{ $sent }で一時停止中です。続けられるようになると、ここから再開します。

macos.desktopimportpage.pausedsubline = { $total }中{ $sent }で一時停止中

macos.desktopimportpage.pillready.plural = { $count ->
   *[other] { $count }件を確認できます
}

macos.desktopimportpage.progressbytes = { $total }中{ $sent }（{ $percent }%）

macos.desktopimportpage.readytoreview = 確認できます

macos.desktopimportpage.recent = 最近

macos.desktopimportpage.recentcomplete = インポート完了 · { $relative }

macos.desktopimportpage.recentcompletea11y = { $name }、インポート完了、{ $relative }。ジャーナルで開きます。

macos.desktopimportpage.recentcompleteplaina11y = { $name }、インポート完了、{ $relative }。

macos.desktopimportpage.recentfailed = インポートできませんでした · { $relative }

macos.desktopimportpage.recentfaileda11y = { $name }、インポートできませんでした、{ $relative }。ジャーナルで開きます。

macos.desktopimportpage.recentfailedplaina11y = { $name }、インポートできませんでした、{ $relative }。

macos.desktopimportpage.recentrowa11y = { $name }、ジャーナルに届きました、{ $relative }。ジャーナルで開きます。

macos.desktopimportpage.recentrowplaina11y = { $name }、ジャーナルに届きました、{ $relative }。

macos.desktopimportpage.remove = 外す

macos.desktopimportpage.remove2 = { $value0 }を外しますか？{ $slot0 }

macos.desktopimportpage.resumingfrom = { $total }中{ $sent }から再開しています

macos.desktopimportpage.reviewdetail = ジャーナルに保存されました。プレビューして確認すると開始します。

macos.desktopimportpage.reviewdetailhour = ジャーナルに保存されました。ジャーナルが待機中のコピーを削除する前に、1時間以内に確認してください。

macos.desktopimportpage.reviewexpired = ジャーナルにある待機中のコピーは期限切れになりました。ファイルは引き続きこのデバイスで保管しています。

macos.desktopimportpage.reviewinyourjournal = ジャーナルで確認

macos.desktopimportpage.reviewiteminyourjournal = ジャーナルで{ $name }を確認

macos.desktopimportpage.savedonthisdevice = このデバイスに保存済み:{ $slot0 }{ $value0 }

macos.desktopimportpage.savingonthisdeviceof = このデバイスに保存しています:{ $slot0 }{ $value1 }個中{ $value0 }個目{ $slot1 }{ $slot2 }

macos.desktopimportpage.screenshotscomeinontheirown = 撮影したスクリーンショット

macos.desktopimportpage.sendagaintoreview = もう一度確認に送る

macos.desktopimportpage.sending = 送信中

macos.desktopimportpage.sendingtoyourjournal = ジャーナルに送信しています…

macos.desktopimportpage.senditemagaintoreview = { $name }をもう一度確認に送る

macos.desktopimportpage.setupscreenshots = スクリーンショットをセットアップ

macos.desktopimportpage.somethingyouwereaddingdidntfinishsavingaddita = 追加中だったものの保存が完了しませんでした。もう一度追加してください。

macos.desktopimportpage.stateannouncement = { $name }、{ $state }

macos.desktopimportpage.statusreadyheadline.plural = { $count ->
   *[other] インポート{ $count }件を確認できます
}

macos.desktopimportpage.takeoutphotos.action.addmissingparts = 足りないパートを追加…

macos.desktopimportpage.takeoutphotos.action.addmoreparts = さらにパートを追加…

macos.desktopimportpage.takeoutphotos.action.cancel = キャンセル

macos.desktopimportpage.takeoutphotos.action.cancelimport = インポートをキャンセル

macos.desktopimportpage.takeoutphotos.action.cancelscan = スキャンをキャンセル

macos.desktopimportpage.takeoutphotos.action.chooseanotherexport = 別のエクスポートを選択…

macos.desktopimportpage.takeoutphotos.action.chooseanotherfolder = 別のフォルダを選択…

macos.desktopimportpage.takeoutphotos.action.choosearchives = アーカイブのパートを選択…

macos.desktopimportpage.takeoutphotos.action.chooseexport = エクスポートを選択…

macos.desktopimportpage.takeoutphotos.action.chooseexporttoresume = 再開するエクスポートを選択…

macos.desktopimportpage.takeoutphotos.action.choosefolder = 展開済みのフォルダを選択…

macos.desktopimportpage.takeoutphotos.action.close = 閉じる

macos.desktopimportpage.takeoutphotos.action.dismiss = 閉じる

macos.desktopimportpage.takeoutphotos.action.done = 完了

macos.desktopimportpage.takeoutphotos.action.locateexport = エクスポートの場所を指定…

macos.desktopimportpage.takeoutphotos.action.openreview = ジャーナルで確認

macos.desktopimportpage.takeoutphotos.action.openupdates = アップデートを開く

macos.desktopimportpage.takeoutphotos.action.remove = 外す

macos.desktopimportpage.takeoutphotos.action.removea11y = 選択から{ $name }を外す

macos.desktopimportpage.takeoutphotos.action.rescantoresume = 再スキャンして再開

macos.desktopimportpage.takeoutphotos.action.scanagain = もう一度スキャン

macos.desktopimportpage.takeoutphotos.action.scanexport = エクスポートをスキャン

macos.desktopimportpage.takeoutphotos.action.startfreshscan = 新しくスキャンを開始

macos.desktopimportpage.takeoutphotos.action.stophere = ここで停止

macos.desktopimportpage.takeoutphotos.action.tryagain = 再試行

macos.desktopimportpage.takeoutphotos.action.viewinjournal = ジャーナルで表示

macos.desktopimportpage.takeoutphotos.availability.featuredisabled = Google Takeoutの写真のスキャンは、このビルドではまだ準備ができていません。エクスポートはそのまま残り、コピーされません。

macos.desktopimportpage.takeoutphotos.availability.markunconfirmed = Google Takeoutのエクスポートをスキャンする前に、ジャーナルのしるしを確認してください。確認するまで、ジャーナルには何も送られません。

macos.desktopimportpage.takeoutphotos.availability.offline = 現在ジャーナルに接続できません。思い出に残る写真のうちどれを取り込むかを選ぶため、solstoneアプリにはジャーナルが必要です。接続してから、もう一度お試しください。

macos.desktopimportpage.takeoutphotos.availability.serviceunavailable = 現在、Google Takeoutの写真のスキャンは利用できません。エクスポートはそのまま残り、コピーされません。

macos.desktopimportpage.takeoutphotos.availability.unpaired = Google Takeoutの写真をインポートするには、ジャーナルを接続してください。思い出に残る写真のうちどれを取り込むかは、ジャーナルが選びます。

macos.desktopimportpage.takeoutphotos.cancelconfirm.heading = 写真の取り込みを停止しますか？

macos.desktopimportpage.takeoutphotos.cancelconfirm.keepgoing = 続ける

macos.desktopimportpage.takeoutphotos.cancelconfirm.matched = { $count ->
   *[other] 写真{ $display }枚はすでにジャーナルの写真と一致していて、関連付けられたままになります。
}

macos.desktopimportpage.takeoutphotos.cancelconfirm.received = { $count ->
   *[other] 写真{ $display }枚はすでにジャーナルに届いていて、そのまま残ります。このインポートの確認や、写真の個別の削除は、ジャーナルでできます。
}

macos.desktopimportpage.takeoutphotos.cancelconfirm.remaining = { $count ->
   *[other] 残りの写真{ $display }枚は取り込まれません。
}

macos.desktopimportpage.takeoutphotos.cancelconfirm.stop = 写真の取り込みを停止

macos.desktopimportpage.takeoutphotos.cancelconfirm.untouched = エクスポートには手を加えません。

macos.desktopimportpage.takeoutphotos.cancelled.bodynone = ジャーナルには何も追加されませんでした。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.cancelled.heading = インポートをキャンセルしました

macos.desktopimportpage.takeoutphotos.cancelled.nomore = これ以上の写真は取り込まれません。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.cancelled.received = { $count ->
   *[other] すでに届いた写真{ $display }枚は、ジャーナルに残ります。
}

macos.desktopimportpage.takeoutphotos.cancelled.stoppedheading = インポートが停止しました

macos.desktopimportpage.takeoutphotos.completed.availability = { $count ->
   *[other] ジャーナルが残す写真は、ジャーナルが説明を付けると、撮影された日に表示されます。
}

macos.desktopimportpage.takeoutphotos.completed.localdups = { $count ->
   *[other] このエクスポート内の重複コピー{ $display }枚を、ローカルでまとめました。
}

macos.desktopimportpage.takeoutphotos.completed.maincopyplain = エクスポートはそのまま主なコピーとして残ります。

macos.desktopimportpage.takeoutphotos.completed.maincopyreceived = エクスポートはそのまま主なコピーとして残ります。このインポートの確認や、写真の個別の削除は、ジャーナルでできます。

macos.desktopimportpage.takeoutphotos.completed.matched.allbody = { $count ->
   *[other] 選んだ写真{ $display }枚はすべて、すでにジャーナルにある写真と一致し、別のコピーを追加せずに関連付けられました。
}

macos.desktopimportpage.takeoutphotos.completed.matched.heading = Google Takeoutの写真が一致しました

macos.desktopimportpage.takeoutphotos.completed.matched.partialbody = { $count ->
   *[other] 選んだ写真のうち{ $display }枚がすでにジャーナルにある写真と一致し、別のコピーを追加せずに関連付けられました。
}

macos.desktopimportpage.takeoutphotos.completed.otherleftout = { $count ->
   *[other] 選んだ写真のうち、ほかの{ $display }枚は、以前ジャーナルで除外されていたため、今回も除外されました。
}

macos.desktopimportpage.takeoutphotos.completed.othermatched = { $count ->
   *[other] 選んだ写真のうち、ほかの{ $display }枚は、すでにジャーナルにある写真と一致し、別のコピーを追加せずに関連付けられました。
}

macos.desktopimportpage.takeoutphotos.completed.othersuppressed = { $count ->
   *[other] 選んだ写真のうち、ほかの{ $display }枚は、以前ジャーナルから外されていたため、今回も除外されました。
}

macos.desktopimportpage.takeoutphotos.completed.received.heading = Google Takeoutの写真を受け取りました

macos.desktopimportpage.takeoutphotos.completed.received.plain = { $count ->
   *[other] 写真{ $display }枚がジャーナルに届きました。
}

macos.desktopimportpage.takeoutphotos.completed.received.single = { $count ->
   *[other] 写真{ $display }枚がジャーナルに届きました（{ $date }）。
}

macos.desktopimportpage.takeoutphotos.completed.received.span = 写真{ $display }枚がジャーナルに届きました（{ $earliest }～{ $latest }）。

macos.desktopimportpage.takeoutphotos.completed.stayedout.allleftout = { $count ->
   *[other] 選んだ写真{ $display }枚はすべて、以前ジャーナルで除外されていたため、今回も除外されました。
}

macos.desktopimportpage.takeoutphotos.completed.stayedout.allsuppressed = { $count ->
   *[other] 選んだ写真{ $display }枚はすべて、以前ジャーナルから外されていたため、今回も除外されました。
}

macos.desktopimportpage.takeoutphotos.completed.stayedout.heading = 新しく追加された写真はありません

macos.desktopimportpage.takeoutphotos.destination = 取り込み先

macos.desktopimportpage.takeoutphotos.details.leftoutreceipt = { $count ->
   *[other] 以前ジャーナルで除外された写真{ $display }枚（今回も除外）
}

macos.desktopimportpage.takeoutphotos.details.linked = { $count ->
   *[other] すでにジャーナルにある写真と一致した{ $display }枚（関連付け済み）
}

macos.desktopimportpage.takeoutphotos.details.localdups = { $count ->
   *[other] エクスポート内でまとめた重複コピー{ $display }枚
}

macos.desktopimportpage.takeoutphotos.details.otherleftout = { $count ->
   *[other] そのほかに除外された項目{ $display }件
}

macos.desktopimportpage.takeoutphotos.details.summary = インポートの詳細

macos.desktopimportpage.takeoutphotos.details.suppressed = { $count ->
   *[other] 以前ジャーナルから外された写真{ $display }枚（今回も除外）
}

macos.desktopimportpage.takeoutphotos.details.unreadable = { $count ->
   *[other] 読み取れない項目{ $display }件をスキップ
}

macos.desktopimportpage.takeoutphotos.details.unsupported = { $count ->
   *[other] 対応していない形式の写真{ $display }枚をスキップ
}

macos.desktopimportpage.takeoutphotos.discovery.a11y.scanphotos = { $name }の写真を確認してスキャン

macos.desktopimportpage.takeoutphotos.discovery.action.scanphotos = 写真をスキャン…

macos.desktopimportpage.takeoutphotos.discovery.guarantee = 元の場所のままスキャンします。アーカイブ全体はコピーされず、思い出に残る写真だけが入り、エクスポートは主なコピーのままです。

macos.desktopimportpage.takeoutphotos.discovery.kindphotos = Google フォトのエクスポートの可能性

macos.desktopimportpage.takeoutphotos.discovery.kindphotosmixedexport = Google フォトのエクスポートの可能性 · 混在エクスポート

macos.desktopimportpage.takeoutphotos.discovery.kindphotosmixedzip = Google フォトのエクスポートの可能性 · 混在ZIP

macos.desktopimportpage.takeoutphotos.discovery.mixedcaveat = このエクスポートに含まれる、ほかのGoogle Takeout製品は、ここではインポートされません。対応しているほかのGoogle Takeout製品を取り込むには、Google フォトを含まない別のエクスポートをリクエストしてください。

macos.desktopimportpage.takeoutphotos.discovery.reasonphotos = ZIPのファイル一覧が、Google フォトに一致しています。

macos.desktopimportpage.takeoutphotos.discovery.reasonphotosgroup = { $count ->
   *[other] パート{ $display }個で、ZIPのファイル一覧がGoogle フォトに一致しています。
}

macos.desktopimportpage.takeoutphotos.empty.noeligible.body = solstoneアプリは、このエクスポートの中に、確認の対象になるJPEGまたはPNGの写真を見つけられませんでした。エクスポートには手を加えません。

macos.desktopimportpage.takeoutphotos.empty.noeligible.heading = 確認の対象になる写真がありません

macos.desktopimportpage.takeoutphotos.empty.nomemorable.body = { $count ->
   *[other] 確認した写真{ $display }枚の中に、思い出に残る写真はありませんでした。エクスポートには手を加えません。
}

macos.desktopimportpage.takeoutphotos.empty.nomemorable.heading = 取り込む思い出に残る写真はありません

macos.desktopimportpage.takeoutphotos.empty.nophotos.body = solstoneアプリは、このエクスポートの中に、確認する写真ファイルを見つけられませんでした。エクスポートには手を加えません。

macos.desktopimportpage.takeoutphotos.empty.nophotos.heading = 確認する写真が見つかりませんでした

macos.desktopimportpage.takeoutphotos.failed.archive.body = アーカイブのパートの1つ以上が、破損しているか不完全なようです。該当するパートをダウンロードし直すか、Google Takeoutで新しいエクスポートをリクエストして、もう一度お試しください。何もコピーされていません。

macos.desktopimportpage.takeoutphotos.failed.archive.bodypartial = アーカイブのパートの1つ以上が、破損しているか不完全なようです。該当するパートをダウンロードし直すか、Google Takeoutで新しいエクスポートをリクエストしてから、再スキャンして残りの写真を取り込んでください。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.failed.archive.heading = このアーカイブを読み取れませんでした

macos.desktopimportpage.takeoutphotos.failed.encrypted.body = solstoneアプリは、パスワードで保護されたアーカイブをスキャンできません。先に展開して、代わりにそのフォルダを選択してください。何もコピーされていません。

macos.desktopimportpage.takeoutphotos.failed.encrypted.heading = 暗号化されたアーカイブを読み取れませんでした

macos.desktopimportpage.takeoutphotos.failed.folder.body = solstoneアプリは、このフォルダの読み取りを完了できませんでした。ショートカット、エイリアス、クラウド上のみのファイルがなく、読み取れるローカルファイルが入っていることを確認して、もう一度お試しください。何もコピーされていません。

macos.desktopimportpage.takeoutphotos.failed.folder.bodypartial = solstoneアプリは、このフォルダの読み取りを完了できませんでした。ショートカット、エイリアス、クラウド上のみのファイルがなく、読み取れるローカルファイルが入っていることを確認してから、再スキャンして残りの写真を取り込んでください。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.failed.folder.heading = このエクスポートのフォルダを読み取れませんでした

macos.desktopimportpage.takeoutphotos.failed.generic.body = インポートが完了する前に問題が発生しました。エクスポートはそのまま残り、コピーされません。

macos.desktopimportpage.takeoutphotos.failed.generic.bodymsg = { $errorMessage } エクスポートはそのまま残り、コピーされません。

macos.desktopimportpage.takeoutphotos.failed.generic.bodypartial = インポートが完了する前に問題が発生しました。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.failed.generic.bodypartialmsg = { $errorMessage } エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.failed.generic.heading = Google Takeoutの写真のインポートを完了できませんでした

macos.desktopimportpage.takeoutphotos.failed.limit.body = このエクスポートのファイル数またはデータ量は、元の場所のままで行う1回のインポートの上限を超えています。番号付きのパートを省くのではなく、Google Takeoutで範囲を絞った完全なエクスポートをリクエストしてください。何もコピーされていません。

macos.desktopimportpage.takeoutphotos.failed.limit.bodypartial = このエクスポートは、元の場所のままで行う1回のインポートの上限を超えました。番号付きのパートを省くのではなく、Google Takeoutで範囲を絞った完全なエクスポートをリクエストしてください。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.failed.limit.heading = エクスポートが大きすぎて一度にインポートできません

macos.desktopimportpage.takeoutphotos.failed.limittgz.body = このTGZのエクスポートは、TGZのインポートの上限を超えました。先に展開してそのフォルダを選ぶか、Google TakeoutでZIPまたは範囲を絞った完全なエクスポートをリクエストしてください。何もコピーされていません。

macos.desktopimportpage.takeoutphotos.failed.limittgz.bodypartial = このTGZのエクスポートは、TGZのインポートの上限を超えました。残りの写真を取り込むには、先に展開してそのフォルダを選ぶか、Google TakeoutでZIPまたは範囲を絞った完全なエクスポートをリクエストしてください。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.failed.limittgz.heading = エクスポートが大きすぎてTGZとしてインポートできません

macos.desktopimportpage.takeoutphotos.failed.space.body = ジャーナルのある場所の空き容量を増やしてから、もう一度始めてください。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.failed.space.bodypartial = ジャーナルのある場所の空き容量を増やしてから、変更していないエクスポートを再スキャンして、残りを取り込んでください。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.failed.space.heading = ジャーナルのための空き容量が足りません

macos.desktopimportpage.takeoutphotos.heading = Google Takeoutの写真

macos.desktopimportpage.takeoutphotos.how.b1 = solstoneアプリは、ZIPまたはTGZのパートか、展開済みのエクスポートフォルダから、写真の日付、場所、お気に入り、そして項目がスクリーンショットか、共有されたものか、ゴミ箱にあるものかを、ローカルで読み取ります。

macos.desktopimportpage.takeoutphotos.how.b2 = ジャーナルは、それらの詳細だけをもとに、思い出に残る写真のうちどれを日々に加えるかを選びます。ファイルのパス、ファイル名、アルバム名、人物の一覧は、このmacに残ります。

macos.desktopimportpage.takeoutphotos.how.b3 = 確認するまで、写真の画像がジャーナルに入ることはありません。確認したあとも、入るのは選んだ写真の小さなコピーだけです。

macos.desktopimportpage.takeoutphotos.how.b4 = 共有された写真は、お気に入りに登録したものでない限り入りません。

macos.desktopimportpage.takeoutphotos.how.b5 = このバージョンは、JPEGとPNGの写真を読み取ります。動画はスキップし、HEICなどのほかの写真形式はスキップして数を数えます。

macos.desktopimportpage.takeoutphotos.how.b6 = TGZのアーカイブでは、確認したあと、選んだ写真のためにもう一度ローカルで読み取る必要があります。

macos.desktopimportpage.takeoutphotos.how.b7 = クラウド上のみのファイルはダウンロードしません。また、Googleにサインインしたり、エクスポートを自動で確認し続けたりすることは決してありません。

macos.desktopimportpage.takeoutphotos.how.trigger = スキャンのしくみ

macos.desktopimportpage.takeoutphotos.interrupted.changedheading = 一時停止中 · エクスポートが変更されました

macos.desktopimportpage.takeoutphotos.interrupted.changedscanbody = スキャン中にエクスポートが変更されたため、新しくスキャンを開始してください。ジャーナルには何も入りませんでした。

macos.desktopimportpage.takeoutphotos.interrupted.changedtransferbody = スキャン後にエクスポートが変更されたため、残りの写真を取り込むには、新しくスキャンを開始してください。

macos.desktopimportpage.takeoutphotos.interrupted.errorbodyinplace = このインポートは、完了する前に中断されました。変更していないエクスポートを再スキャンし、もう一度確認して、残りの写真を取り込んでください。

macos.desktopimportpage.takeoutphotos.interrupted.errorbodyinplacemsg = { $errorMessage } 変更していないエクスポートを再スキャンし、もう一度確認して、残りの写真を取り込んでください。

macos.desktopimportpage.takeoutphotos.interrupted.errorbodyrechoose = このインポートは、完了する前に中断されました。変更していないエクスポートをもう一度選んで再スキャンし、残りの写真を取り込むことを確認してください。

macos.desktopimportpage.takeoutphotos.interrupted.errorbodyrechoosemsg = { $errorMessage } 変更していないエクスポートをもう一度選んで再スキャンし、残りの写真を取り込むことを確認してください。

macos.desktopimportpage.takeoutphotos.interrupted.missingbody = ドライブを再接続するか、変更していないエクスポートの場所を指定して再スキャンし、残りの取り込みを完了してください。

macos.desktopimportpage.takeoutphotos.interrupted.missingheading = 再開できませんでした · エクスポートが見つかりません

macos.desktopimportpage.takeoutphotos.interrupted.offlineautobody = この実行の期限が切れる前にジャーナルが再接続すると、自動で再開します。そうでない場合は、変更していないエクスポートを再スキャンして完了できます。

macos.desktopimportpage.takeoutphotos.interrupted.offlineautoheading = 一時停止中 · ジャーナルを待っています

macos.desktopimportpage.takeoutphotos.interrupted.offlinemanualheading = 一時停止中 · ジャーナルに接続できません

macos.desktopimportpage.takeoutphotos.interrupted.offlinemanualinplacebody = ジャーナルに接続できませんでした。再接続したら、変更していないエクスポートを再スキャンし、もう一度確認して、残りの写真を取り込んでください。

macos.desktopimportpage.takeoutphotos.interrupted.offlinemanualrechoosebody = ジャーナルに接続できませんでした。再接続したら、変更していないエクスポートをもう一度選んで再スキャンし、残りの写真を取り込むことを確認してください。

macos.desktopimportpage.takeoutphotos.interrupted.restartbodyinplace = { $count ->
   *[other] 取り込む写真があと{ $display }枚残っています。変更していないエクスポートを再スキャンし、もう一度確認して、残りを取り込んでください。
}

macos.desktopimportpage.takeoutphotos.interrupted.restartbodyrechoose = { $count ->
   *[other] 取り込む写真があと{ $display }枚残っています。変更していないエクスポートをもう一度選んで再スキャンし、残りを取り込むことを確認してください。
}

macos.desktopimportpage.takeoutphotos.interrupted.restartbodyunknown = 前回のインポートは完了しませんでした。変更していないエクスポートをもう一度選んで再スキャンし、残りの写真を取り込むことを確認してください。

macos.desktopimportpage.takeoutphotos.interrupted.restartheadingcounts = { $count ->
   *[other] 選んだ写真{ $totalDisplay }枚中{ $doneDisplay }枚でインポートを一時停止中
}

macos.desktopimportpage.takeoutphotos.interrupted.restartheadingplain = インポートは一時停止中

macos.desktopimportpage.takeoutphotos.interrupted.scanbody = ジャーナルには何も入りませんでした。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.interrupted.scanheading = スキャンが完了しませんでした

macos.desktopimportpage.takeoutphotos.issue.cloud.body = solstoneアプリは、ダウンロードが始まらないように、クラウド上のみのファイルを開きません。先にエクスポート全体をローカルにダウンロードしてから、もう一度選んでください。

macos.desktopimportpage.takeoutphotos.issue.cloud.heading = { $count ->
   *[other] ファイル{ $display }個がこのmacにダウンロードされていません
}

macos.desktopimportpage.takeoutphotos.issue.gap.bodyplural = Google Takeoutでは、写真とその日付のファイルが別々のパートに入ることがあります。パートをまたいで写真と日付のファイルが対応するように、スキャンの前にパート{ $missing }を追加してください。

macos.desktopimportpage.takeoutphotos.issue.gap.bodysingular = Google Takeoutでは、写真とその日付のファイルが別々のパートに入ることがあります。パートをまたいで写真と日付のファイルが対応するように、スキャンの前にパート{ $missing }を追加してください。

macos.desktopimportpage.takeoutphotos.issue.gap.headingplural = パート{ $missing }がありません

macos.desktopimportpage.takeoutphotos.issue.gap.headingsingular = パート{ $missing }がありません

macos.desktopimportpage.takeoutphotos.issue.location.body = ショートカット、エイリアス、ネットワークフォルダではなく、ローカルドライブ上のファイルかフォルダを選んでください。何もコピーされていません。

macos.desktopimportpage.takeoutphotos.issue.location.heading = エクスポートの場所に対応していません

macos.desktopimportpage.takeoutphotos.issue.mixed.body = 1つのGoogle Takeoutのエクスポートから、重複のない番号付きのZIPまたはTGZのパートを選んでください。

macos.desktopimportpage.takeoutphotos.issue.mixed.heading = これらのパートは一緒にスキャンできません

macos.desktopimportpage.takeoutphotos.issue.notphotos.body = solstoneアプリは、選んだものの中にGoogle フォトのエクスポートを見つけられませんでした。ファイルには手を加えません。

macos.desktopimportpage.takeoutphotos.issue.notphotos.bodysuggested = これはGoogle フォトではなく、{ $kind }のようです。代わりに「ファイルを選択…」から選んでください。

macos.desktopimportpage.takeoutphotos.issue.notphotos.heading = ここにGoogle フォトは見つかりませんでした

macos.desktopimportpage.takeoutphotos.issue.pickerlimit.body = 一度に選べるアーカイブのパートは128個までなので、以前に選んだパートも含めて、この選択は解除されました。「さらにパートを追加…」を使って、すべてのパートを最大128個ずつ選び直してから、スキャンを1回だけ開始してください。この上限は、新しいエクスポートが必要だという意味ではありません。以前のインポートと、一時停止中のインポートには影響しません。

macos.desktopimportpage.takeoutphotos.issue.pickerlimit.heading = 一度に選んだアーカイブのパートが多すぎます

macos.desktopimportpage.takeoutphotos.issue.unreadable.body = solstoneアプリは、このローカルのエクスポートを開けませんでした。ファイルがローカルドライブ上にあって読み取れることを確認して、もう一度お試しください。何もコピーされていません。

macos.desktopimportpage.takeoutphotos.issue.unreadable.heading = 選んだものを読み取れませんでした

macos.desktopimportpage.takeoutphotos.picker.helper = 1つのエクスポートのZIPまたはTGZのパートをすべて選ぶか、展開済みのGoogle Takeoutのフォルダを選んでください。

macos.desktopimportpage.takeoutphotos.preparing.archives = { $count ->
   *[other] アーカイブのパート{ $display }個を選択済み（{ $size }）
}

macos.desktopimportpage.takeoutphotos.preparing.folder = 展開済みのエクスポートフォルダ: { $folder }

macos.desktopimportpage.takeoutphotos.preparing.tgznote = TGZのパートは先頭から順に読み取られるため、スキャンと、選んだ写真の取り込みで、それぞれ1回ずつアーカイブをローカルで読み取ります。

macos.desktopimportpage.takeoutphotos.preparing.unknowntotal = { $count ->
   *[other] パート{ $parts }を選択しています。Google Takeoutはエクスポートのパートの数を示さないため、残りのパートがあれば、スキャンの前に追加してください。
}

macos.desktopimportpage.takeoutphotos.prescan.disclosure = エクスポートは今の場所にそのまま残り、これからも主なコピーです。solstoneアプリがアーカイブ全体をコピーすることは決してなく、思い出に残る写真だけが小さなコピーとして入ります。大きなエクスポートは、ローカルでの読み取りに時間がかかることがあります。

macos.desktopimportpage.takeoutphotos.recap.leftout = { $count ->
   *[other] 選んだ写真のうち{ $display }枚は以前ジャーナルで除外されていたため、今回も除外されました。
}

macos.desktopimportpage.takeoutphotos.recap.matched = { $count ->
   *[other] 選んだ写真のうち{ $display }枚がすでにジャーナルにある写真と一致し、関連付けられたままになっています。
}

macos.desktopimportpage.takeoutphotos.recap.none = 新しく届いた写真はまだありません。

macos.desktopimportpage.takeoutphotos.recap.received = { $count ->
   *[other] 写真{ $display }枚はすでにジャーナルに届いていて、そのまま残ります。
}

macos.desktopimportpage.takeoutphotos.recap.suppressed = { $count ->
   *[other] 選んだ写真のうち{ $display }枚は以前ジャーナルから外されていたため、今回も除外されました。
}

macos.desktopimportpage.takeoutphotos.review.body = スキャンが完了しました。何かが入る前に、選んだ写真、期間、詳細をジャーナルで確認してください。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.review.bodyresuming = 変更していないエクスポートの再スキャンが完了しました。残りの写真を取り込むには、ジャーナルで確定してください。エクスポートはそのまま残ります。

macos.desktopimportpage.takeoutphotos.review.heading = ジャーナルで確認できます

macos.desktopimportpage.takeoutphotos.review.headingresuming = ジャーナルで確定できます

macos.desktopimportpage.takeoutphotos.scan.localdetail = 写真の詳細を読み取り、日付をローカルで対応させています。写真はまだ取り込まれていません。

macos.desktopimportpage.takeoutphotos.scan.localheading = エクスポートを元の場所のままスキャンしています…

macos.desktopimportpage.takeoutphotos.scan.partcounter = パート{ $done }/{ $total }

macos.desktopimportpage.takeoutphotos.scan.photoschecked = { $count ->
   *[other] 写真{ $display }枚を確認済み
}

macos.desktopimportpage.takeoutphotos.scan.photosfound = { $count ->
   *[other] 写真{ $display }枚が見つかりました
}

macos.desktopimportpage.takeoutphotos.scan.selectingdetail = ジャーナルが、それらの詳細をもとに、どの写真を日々に加えるかを選んでいます。写真はまだ取り込まれていません。

macos.desktopimportpage.takeoutphotos.scan.selectingheading = ジャーナルを使って思い出に残る写真を選んでいます…

macos.desktopimportpage.takeoutphotos.scan.unreadableskipped = { $count ->
   *[other] 読み取れない項目{ $display }件をスキップ
}

macos.desktopimportpage.takeoutphotos.scan.unsupportedskipped = { $count ->
   *[other] 対応していない形式の写真{ $display }枚をスキップ
}

macos.desktopimportpage.takeoutphotos.tile.attention = Google Takeoutの写真 · インポートを開いて理由を確認

macos.desktopimportpage.takeoutphotos.tile.paused = Google Takeoutの写真

macos.desktopimportpage.takeoutphotos.tile.review = Google Takeoutの写真を確認

macos.desktopimportpage.takeoutphotos.tile.scanning = Google Takeoutの写真

macos.desktopimportpage.takeoutphotos.tile.scanningword = スキャン中

macos.desktopimportpage.takeoutphotos.tile.sending = { $count ->
   *[other] Google Takeoutの写真{ $totalDisplay }枚中{ $doneDisplay }枚
}

macos.desktopimportpage.takeoutphotos.transfer.arrived = { $count ->
   *[other] 写真{ $display }枚がジャーナルに届きました。
}

macos.desktopimportpage.takeoutphotos.transfer.availability = ジャーナルが残す写真は、ジャーナルが説明を付けると、撮影された日に表示されます。

macos.desktopimportpage.takeoutphotos.transfer.heading = 選んだ写真を取り込んでいます…

macos.desktopimportpage.takeoutphotos.transfer.linked = { $count ->
   *[other] 写真{ $display }枚がすでにジャーナルにある写真と一致し、別のコピーを追加せずに関連付けられました。
}

macos.desktopimportpage.takeoutphotos.transfer.progressarrived = { $count ->
   *[other] 写真{ $totalDisplay }枚中{ $doneDisplay }枚がジャーナルに届きました
}

macos.desktopimportpage.takeoutphotos.transfer.progressfinished = { $count ->
   *[other] 選んだ写真{ $totalDisplay }枚中{ $doneDisplay }枚が完了
}

macos.desktopimportpage.takeoutphotos.transfer.tgznote = 選んだ写真をTGZのアーカイブからローカルで読み取っています。

macos.desktopimportpage.takeoutphotos.transfer.unreadableskipped = { $count ->
   *[other] スキャン中に、読み取れない項目{ $display }件をスキップしました。
}

macos.desktopimportpage.takeoutphotos.transfer.unsupportedskipped = { $count ->
   *[other] スキャン中に、対応していない形式の写真{ $display }枚をスキップしました。
}

macos.desktopimportpage.takeoutphotos.unsupported.body = 元の場所のままスキャンしたGoogle Takeoutから写真を選ぶには、ジャーナルのアップデートが必要です。エクスポートはそのまま残り、コピーされません。

macos.desktopimportpage.takeoutphotos.unsupported.heading = Google Takeoutの写真をインポートするには、ジャーナルをアップデートしてください

macos.desktopimportpage.thecopyisalreadygonesothisonlyclearsitfromher = コピーはすでにないため、ここの表示から消えるだけです。

macos.desktopimportpage.thecopyonthisdeviceismissing = このデバイス上のコピーがありません

macos.desktopimportpage.thereisntenoughroomonthisdevice = このデバイスには十分な空き容量がありません

macos.desktopimportpage.thiscouldntbereadadditagain = 読み取れませんでした。もう一度追加してください

macos.desktopimportpage.thisdevicecantconvertthisphoto = このデバイスはこの写真を変換できません

macos.desktopimportpage.thisremovesthecopyonthisdevicesoitwontreachyo = このデバイス上のコピーを削除するため、ジャーナルには届きません。

macos.desktopimportpage.thisremovesthecopyonthisdeviceyourjournalmays = このデバイス上のコピーを削除します。ジャーナルにある待機中のコピーは、破棄するか、期限が切れるまで残ります。

macos.desktopimportpage.tilediscovery.plural = { $count ->
   *[other] エクスポートの可能性があるもの{ $count }件
}

macos.desktopimportpage.tilediscoverya11y.plural = { $count ->
   *[other] インポート、エクスポートの可能性があるもの{ $count }件
}

macos.desktopimportpage.tilefiles.plural = { $count ->
   *[other] ファイル{ $count }個
}

macos.desktopimportpage.tileitems.plural = { $count ->
   *[other] { $count }件
}

macos.desktopimportpage.tileprogress = { $total }中{ $sent }

macos.desktopimportpage.tileprogressmore.plural = { $count ->
   *[other] { $total }中{ $sent } · ほか{ $count }件が待機中
}

macos.desktopimportpage.tileready.plural = { $count ->
   *[other] ジャーナルで{ $count }件を確認できます
}

macos.desktopimportpage.tilevalue = { $state }。{ $subline }。

macos.desktopimportpage.tilewaiting.plural = { $count ->
   *[other] { $count }件が待機中
}

macos.desktopimportpage.trynow = 今すぐ試す

macos.desktopimportpage.trynowitem = 今すぐ試す、{ $name }

macos.desktopimportpage.uploadexpired = この未完了のインポートは、もうジャーナルで待機していません。最初からやり直すには、もう一度お試しください。

macos.desktopimportpage.waiting = 待機中

macos.desktopimportpage.waitingforjournal = ジャーナルを待っています

macos.desktopimportpage.waitingforreconnect = ジャーナルの再接続を待っています。

macos.desktopimportpage.waitingforyourreview = 確認待ち

macos.desktopimportpage.waitingtogotoyourjournal = ジャーナルに入るのを待っています

macos.desktopimportpage.yourjournalcanttakethiskindoffile = ジャーナルはこの種類のファイルを受け取れません

macos.desktopimportpage.yourjournalstoppedacceptingthisdeviceimportsw = ジャーナルがこのデバイスを受け付けなくなりました。もう一度ペアリングするまで、インポートはここで待機します。

macos.desktopshellchrome.closed = 閉じています

macos.desktopshellchrome.open = 開いています

macos.desktopshellchrome.sidebar = サイドバー

macos.desktopsource.computersoundtakesin = macが再生する音（通話とメディアの音を含みます）を受け取り、そのすべてがジャーナルに入ります。

macos.desktopsource.goesalongwithit = 一緒に入るもの

macos.desktopsource.lasttakenin = 最終受け取り

macos.desktopsource.leftout = 含めないもの

macos.desktopsource.microphones = マイク

macos.desktopsource.sofar = これまで

macos.desktopsource.thislistappliesto = このリストはアクティビティにも適用されます

macos.desktopsource.thislistappliesto2 = このリストはアクティビティとブラウザにも適用されます

macos.desktopsource.thislistappliesto3 = このリストは画面とアクティビティにも適用されます

macos.glow.close.a11y = glowを閉じる

macos.glow.editor.placeholder.a11y = 入力した考え

macos.glow.guide.desktop.body = 音声モードではマイクがオンになり、共有したものは直接ジャーナルに入ります。glowを使うと、自分の声をジャーナルに教えることにもなります。

macos.glow.guide.desktop.body.micdenied = マイクへのアクセスがオフのため、glowは文字入力モードで開きます。入力した内容は直接ジャーナルに入ります。

macos.glow.guide.desktop.cta = わかりました

macos.glow.guide.desktop.title = glowのしくみ

macos.glow.guide.footer.desktop = 文字を入力すると、マイクはミュートされます。ほかへの切り替え、最小化、画面のロックでも、glowは終わります。

macos.glow.guide.footer.shortcuts.desktop = glowの設定でキーボードショートカットを設定すると、どこからでもglowを開けます。

macos.glow.guide.mic.muted.a11y = マイクはミュート中

macos.glow.guide.mic.on.a11y = マイクはオン

macos.glow.guide.motion.pause.a11y = アニメーションを一時停止

macos.glow.guide.motion.play.a11y = アニメーションを再生

macos.glow.guide.tile.finish.caption.mac = esc、⌘W、または右上にポインターを合わせて×

macos.glow.guide.tile.finish.title = 終える

macos.glow.guide.tile.open.caption.mac = アプリ内で⌘G · メニューバー

macos.glow.guide.tile.open.title = glowを開く

macos.glow.guide.tile.type.caption.desktop = 中央をクリックするか、文字を入力

macos.glow.guide.tile.type.title = 代わりに文字を入力

macos.glow.guide.tile.voice.caption.mac = 端をクリック、または⌘⇧M

macos.glow.guide.tile.voice.title = 音声に戻る

macos.glow.home.action.hint.desktop = 話したり文字を入力したりしてジャーナルに残せる、非公開のスペースを開きます

macos.glow.menu.item = glowを開く

macos.glow.mode.type.a11y = 文字入力に切り替える

macos.glow.mode.voice.a11y = 音声に切り替える

macos.glow.name = glow

macos.glow.settings.guide.button = glowのしくみを表示

macos.glow.settings.inputs.heading = 入力

macos.glow.settings.mic.default = システムのデフォルト

macos.glow.settings.mic.denied = マイクへのアクセスはオフです

macos.glow.settings.mic.label = マイク

macos.glow.settings.mic.listfailed = マイクを一覧表示できませんでした

macos.glow.settings.mic.none = マイクが見つかりません

macos.glow.settings.mic.selectedmissing = { $name }は接続されていません

macos.glow.settings.openossettings = 設定を開く

macos.glow.settings.savefailed = glowの設定を保存できませんでした。しばらくしてから、もう一度お試しください。

macos.glow.settings.scene.garden = 庭

macos.glow.settings.scene.heading = シーン

macos.glow.settings.scene.stars = 星

macos.glow.settings.sensitivity.heading = 声の感度

macos.glow.settings.sensitivity.help = 静かな声に、シーンがどのくらい強く反応するかを設定します。

macos.glow.settings.sensitivity.reset = 3xにリセット

macos.glow.settings.shortcut.heading = キーボードショートカット

macos.glow.settings.shortcut.help = このコンピューターのどこからでもglowを開きます。

macos.glow.settings.title = glow

macos.glow.state.micdenied.desktop = マイクはオフです · 文字入力のみ

macos.glow.state.miclost = マイクの接続が切れました · 文字入力に切り替えました

macos.glow.state.micmissing = マイクが見つかりません · 文字入力のみ

macos.glow.state.micselectedmissing = 選択したマイクは接続されていません · 文字入力のみ

macos.glow.state.micunavailable = マイクは利用できません · 文字入力のみ

macos.glow.state.notready = このデバイスでは、glowの準備がまだできていません。ジャーナルからのセットアップをまだ完了する必要があります。

macos.glow.state.openfailed = 現在、glowを開けません。しばらくしてから、もう一度お試しください。

macos.glow.state.savefailed.generic = このデバイスにglowを保存できませんでした。しばらくしてから、もう一度お試しください。

macos.glow.state.savefailed.storagefull = ストレージがいっぱいのため、glowを保存できませんでした。このデバイスの空き容量を増やして、もう一度お試しください。

macos.glow.state.sendconflict = glowをジャーナルに追加できなかったため、このデバイスに残っています。

macos.importlogic.yourjournalcouldntacceptthis = ジャーナルはこれを受け付けられませんでした。

macos.info.cfbundledisplayname = solstone

macos.info.cfbundlename = solstone

macos.info.nsappleeventsusagedescription = メモをインポートするとき、solstoneアプリはこのmacにあるAppleの「メモ」アプリからメモを読み取り、そのすべてがジャーナルに入ります。

macos.info.nsdesktopfolderusagedescription = スクリーンショットをオンにすると、solstoneアプリはデスクトップにあるスクリーンショットを受け取ります。また、選択したフォルダからメモとファイルを受け取ります。探すよう指示すると、デスクトップにエクスポートがないかを調べます。ジャーナルに入るのは、自分で選んだものだけです。

macos.info.nsdocumentsfolderusagedescription = 探すよう指示すると、solstoneアプリは「書類」フォルダにエクスポートがないかを調べます。また、選択したフォルダからメモ、スクリーンショット、ファイルを受け取ります。ジャーナルに入るのは、自分で選んだものだけです。

macos.info.nsdownloadsfolderusagedescription = 探すよう指示すると、solstoneアプリは「ダウンロード」フォルダにエクスポートがないかを調べます。また、選択したフォルダからメモ、スクリーンショット、ファイルを受け取ります。ジャーナルに入るのは、自分で選んだものだけです。

macos.info.nshumanreadablecopyright.mark = © 2026 { $company }. All rights reserved.

macos.info.nslocalnetworkusagedescription = 共有したものをsolstoneアプリが受け取り、そのすべてがジャーナルに入ります。

macos.info.nsmicrophoneusagedescription = 共有したものをsolstoneアプリが受け取り、そのすべてがジャーナルに入ります。

macos.info.nsphotolibraryusagedescription = solstoneアプリはライブラリにある写真の詳細を読み取り、ジャーナルが選んだ写真だけを小さなコピーとして受け取って、ジャーナルに追加します。ライブラリの内容は何も変更されません。非表示の写真が読み取られることは決してありません。

macos.info.nsscreencaptureusagedescription = 共有したものをsolstoneアプリが受け取り、そのすべてがジャーナルに入ります。

macos.info.nssystemaudiorecordingusagedescription = 共有したものをsolstoneアプリが受け取り、そのすべてがジャーナルに入ります。

macos.journalauth.callback.received = このタブは閉じてかまいません。結果は、ジャーナルに戻って確認してください。

macos.journalauth.callback.rejected = このページではサインインを完了できませんでした。ジャーナルに戻って現在の状況を確認するか、そこでもう一度始めてください。

macos.journallocalhttpclient.noanswer = 応答がありません:{ $slot0 }{ $value0 }

macos.journallocalhttpclient.status = ステータス{ $value0 }:{ $slot0 }{ $value1 }{ $slot1 }

macos.journallocalhttpclient.theanswerheldno = 応答に、使えるリンクが含まれていませんでした

macos.journalupdatedestinationview.openingjournal = journalアプリを開いています…

macos.journalupdatedestinationview.openjournalapp = journalアプリを開く

macos.journalwindow.exitfullscreen = フルスクリーンを解除

macos.logs.exportfailed = このmacの最近のログを読み取れませんでした。もう一度お試しください。

macos.logs.previewsubset = 全{ $total }件のうち、最新の{ $shown }件を表示しています。保存すると、すべての項目が書き出されます。

macos.migration.checkingforthejournalapp = journalアプリがあるか確認しています

macos.migration.checkingthejournalapp = journalアプリを確認しています

macos.migration.checkingthesavedjournalkey = 保存済みのジャーナルのキーを確認しています

macos.migration.couldntfindapplicationssolstonedidnot = /Applicationsが見つかりませんでした。solstoneはジャーナルのリンクを変更していません。

macos.migration.gettingjournalready = journalアプリを準備しています

macos.migration.gettingthejournalapp = journalアプリを入手しています

macos.migration.installingthejournalapp = journalアプリをインストールしています

macos.migration.journaldidntfinishsetupintime = journalアプリのセットアップが時間内に完了しませんでした。solstoneはジャーナルのリンクを変更していません。

macos.migration.journalhandoffcouldntfinishsolstonedid = ジャーナルの引き継ぎを完了できませんでした。solstoneはジャーナルのリンクを変更していません。

macos.migration.journalhandoffstoppedsolstonedidnotchange = ジャーナルの引き継ぎが停止しました。solstoneはジャーナルのリンクを変更していません。

macos.migration.journalisstillopenquitjournaland = journalアプリがまだ開いています。journalアプリを終了して、もう一度お試しください。

macos.migration.linkingsolstonetothejournalapp = solstoneをjournalアプリにリンクしています

macos.migration.openingjournal = journalアプリを開いています

macos.migration.preparingyourjournal = ジャーナルを準備しています

macos.migration.readytomoveyourjournalintoits = ジャーナルを専用のアプリに移す準備ができました

macos.migration.sendingkeptsegmentstoyourjournal = 残してある区間をジャーナルに送信しています

macos.migration.solstonecouldntfindyourjournalfolder = solstoneはジャーナルのフォルダを見つけられませんでした。設定を開いて、ジャーナルをもう一度選択してください。

macos.migration.thejournalappisntavailableyet = journalアプリはまだ利用できません。solstoneがすべてをこのmacで安全に保管しています

macos.migration.thisjournaldidntacceptsolstones = このジャーナルは、solstoneの保存済みのキーを受け付けませんでした。solstoneはリンクを変更していません。

macos.migration.waitingforjournaltofinishsetup = journalアプリのセットアップの完了を待っています

macos.migration.yourjournalappisready = journalアプリの準備ができました

macos.pause.deckhours = { $count ->
   *[other] 一時停止中、残り{ $count }時間
}

macos.pause.deckhoursminutes = { $count ->
   *[other] 一時停止中、残り{ $count }時間{ $minutes }分
}

macos.pause.hoursleft = { $count ->
   *[other] 一時停止中、残り{ $count }時間
}

macos.pause.hoursminutesleft = { $count ->
   *[other] 一時停止中、残り{ $count }時間{ $minutes }分
}

macos.pause.minutesleft = { $count ->
   *[other] 一時停止中、残り{ $count }分
}

macos.pause.secondsleft = { $count ->
   *[other] 一時停止中、残り{ $count }秒
}

macos.pausemanager.hrs = { $value0 }時間{ $slot0 }

macos.pausemanager.hrsmins = { $value0 }時間{ $value1 }分{ $slot0 }{ $slot1 }{ $slot2 }

macos.pausemanager.mins.plural = { $count ->
   *[other] { $count }分
}

macos.pausemanager.n1hr = 1時間

macos.pausemanager.secs = { $value0 }秒{ $slot0 }

macos.screenshot.accesstoyourfolder = solstoneアプリの{ $name }フォルダへのアクセスはオフです。

macos.screenshot.allofit = すべて

macos.screenshot.allow = 許可

macos.screenshot.ascreenshotalreadyin = すでにジャーナルにあるスクリーンショットは、フォルダから削除してもジャーナルに残ります。

macos.screenshot.ascreenshotcopiedto = クリップボードにコピーしたスクリーンショットは保存されないため、入りません。

macos.screenshot.checking = 確認しています…

macos.screenshot.chooseafolder = フォルダを選択…

macos.screenshot.choosehowfarback = どこまでさかのぼるかを選んでから取り込みます。

macos.screenshot.couldntcountyour = スクリーンショットの枚数を数えられませんでした。

macos.screenshot.folder = フォルダ

macos.screenshot.folderunreadable = 現在、{ $name }フォルダを読み取れません。

macos.screenshot.from = { $line }から

macos.screenshot.frombeforetoday = 今日より前の分

macos.screenshot.lastchecked = 最終確認

macos.screenshot.moreaboutthis = これについて詳しく

macos.screenshot.nothingfrombeforetoday = 今日より前はなし

macos.screenshot.onlywhatthesolstone = solstoneアプリがスクリーンショットだと判別できるものだけが入ります。

macos.screenshot.opensystemsettings = システム設定を開く

macos.screenshot.otherfilesinstay = { $name }内のほかのファイルは、今の場所に残ります。

macos.screenshot.otherfilesonyour = { $name }にあるほかのファイルは、今の場所に残ります。

macos.screenshot.pageprogresscount = { $count ->
   *[other] { $count }枚中{ $done }枚が完了
}

macos.screenshot.screenshots2 = スクリーンショット

macos.screenshot.screenshotsalreadyinyour = すでにジャーナルにあるスクリーンショットが、もう一度取り込まれることはありません。

macos.screenshot.screenshotsnowsaveto = スクリーンショットの保存先が{ $name }になりました。solstoneアプリには、そのフォルダへのアクセス権が必要です。

macos.screenshot.screenshotsonthismac = このmacのスクリーンショットは、{ $name }に保存されます。solstoneアプリには、そのフォルダへのアクセス権が必要です。

macos.screenshot.screenshotsyoutakewhile = 一時停止中に撮ったスクリーンショットは入りません。

macos.screenshot.startfromtoday = 今日から始める

macos.screenshot.thelast30days = 過去30日間

macos.screenshot.thelast6months = 過去6か月間

macos.screenshot.thelastyear = 過去1年間

macos.screenshot.waitingforajournal = ジャーナルのアップデートを待っています。スクリーンショットはこのmacで待機します。

macos.screenshot.waitingtogoto = ジャーナルに入るのを待っています

macos.screenshot.whatsalreadyin = すでにジャーナルにあるものは、一時停止してもオフにしても残ります。

macos.screenshot.whilethisison = オンの間、solstoneアプリはこのmacで撮ったスクリーンショットを受け取り、ジャーナルは1枚ずつ、撮った時刻（分）のところに残します。

macos.screenshot.youllseehow = 取り込む前に、スクリーンショットが何枚あるかを確認できます。

macos.screenshotcopy.screenshots.plural = { $count ->
   *[other] スクリーンショット{ $display }枚
}

macos.settingsview.activitykeepsgoingwhenyoupauseandwhenscreenan = アクティビティは、一時停止しても、画面がオフでも続きます。

macos.settingsview.addsappnameswindowtitlesandactiveoridletimeto = アプリ名、ウィンドウのタイトル、操作中または操作なしの時間をジャーナルに追加します。{ $value0 }を許可すると、ブラウザのアドレスも追加します。画面の受け取りと同時に開始し、一時停止も連動します。{ $slot0 }

macos.settingsview.allowforactivity = アクティビティに{ $value0 }を許可{ $slot0 }{ $slot1 }

macos.settingsview.appname = アプリ名

macos.settingsview.atypednameworksonlywhenitmatchestheappsnameex = 入力した名前は、「現在開いているアプリ」に表示されるアプリの名前と完全に一致する場合にのみ機能します。

macos.settingsview.calculating = 計算中

macos.settingsview.checkedonsafari27chrome154edge154andbrave196s = 確認したのはSafari 27、Chrome 154、Edge 154、Brave 1.96で、どれも英語に設定した状態です。ブラウザのアップデートや別の言語によってタイトルが変わることがあり、その場合、そこでのプライベートウィンドウがジャーナルに入る可能性があります。これらのブラウザの新しいウィンドウは、確認が済むまでの少しの間、ジャーナルに入りません。これをオフにすると、読み取りは止まります。アクセス権も取り消すには、システム設定の「プライバシーとセキュリティ」にある{ $value0 }で、solstoneを外してください。{ $slot0 }

macos.settingsview.disablemicrophone = マイクをオフにする

macos.settingsview.pausescreenandaudiowhileprotectedvideoisonscr = 保護された動画が画面に表示されている間は、画面と音声を一時停止

macos.settingsview.pausesscreenandaudiowhilesupportedstreamingvi = 対応している動画配信のアプリまたはウェブサイトが表示されている間、画面と音声を一時停止して、動画が真っ黒にならないようにします。サービス名とウィンドウのタイトルを示した短いメモがジャーナルに入ります。

macos.settingsview.protectedvideoneedsscreenrecording = 現在、solstoneが一時停止するのはApple TVとPrime Videoのアプリだけです。動画配信のウェブサイトと、下に追加した名前でも一時停止するには、ウィンドウのタイトルを読み取れるように「画面収録」へのアクセスが必要です。許可しても、画面の受け取りは始まりません。

macos.settingsview.silencemusicincomputersound = コンピューターの音に含まれる音楽を無音にする

macos.settingsview.silencesportionsofcomputersoundwheremusicisde = コンピューターの音のうち、音楽が検出され、発話がない部分を無音にします。

macos.settingsview.thisneedsopenssystemsettings = これには{ $value0 }が必要です。solstoneはこのアクセス権を使って、これらのブラウザがアクセシビリティのツールに渡すウィンドウのタイトルを読み取り、アクセスが機能していることを確認します。許可すると、アクティビティの設定でオフにしない限り、アクティビティがブラウザのアドレスをジャーナルに追加できるようにもなります。これをオンにすると、これらのブラウザがまだ許可されていない場合は、システム設定が開きます。
macos.settingsview.thisneedssolstoneusesittoreadthewindowtitlest = これには{ $value0 }が必要です。solstoneはこのアクセス権を使って、これらのブラウザがアクセシビリティのツールに渡すウィンドウのタイトルを読み取り、アクセスが機能していることを確認します。許可すると、アクティビティの設定でオフにしない限り、アクティビティがブラウザのアドレスをジャーナルに追加できるようにもなります。これをオンにすると、許可を求めます。{ $slot0 }

macos.settingsview.turningthisonasksforsolstoneusesittoreadthese = これをオンにすると、{ $value0 }の許可を求めます。solstoneはこのアクセス権を使って、これらのブラウザのウィンドウのタイトルを読み取り、アクセスが機能していることを確認します。許可すると、アクティビティの設定でオフにしない限り、アクティビティがブラウザのアドレスをジャーナルに追加できるようにもなります。{ $slot0 }
macos.settingsview.turningthisonneedsopenssystemsettings = これをオンにするには{ $value0 }が必要です。これらのブラウザがまだ許可されていない場合は、システム設定が開きます。solstoneはこのアクセス権を使って、これらのブラウザのウィンドウのタイトルを読み取り、アクセスが機能していることを確認します。許可すると、アクティビティの設定でオフにしない限り、アクティビティがブラウザのアドレスをジャーナルに追加できるようにもなります。

macos.settingsview.waitingforallowsolstoneinsystemsettingsitasks = { $value0 }の許可を待っています。システム設定でsolstoneを許可してください。macのパスワードの入力を求められます。それまでの間、Safari、Chrome、Edge、Braveのプライベートウィンドウはジャーナルに入ります。{ $slot0 }
macos.settingsview.waitingforbrowsersinsystemsettings = { $value0 }の許可を待っています。システム設定で、これらのブラウザに対してsolstoneを許可してください。それまでの間、Safari、Chrome、Edge、Braveのプライベートウィンドウはジャーナルに入ります。

macos.setupdownloadfooter.cancelled = キャンセル済み

macos.setupdownloadfooter.downloading = ダウンロードしています…

macos.setupdownloadfooter.ready = 準備完了

macos.setupscreenframe.screen = 画面

macos.shortcut.key = キー{ $code }

macos.shortcut.space = Space

macos.social.join.discard = 招待を破棄

macos.social.join.feedback.needsupdate = たった今確認しました。ジャーナルはまだこの招待を開けません。

macos.social.join.feedback.notready = たった今確認しました。ジャーナルはまだセットアップ中か復元中です。

macos.social.join.feedback.unreachable = 現在、ジャーナルを確認できません。招待は引き続きこのデバイスに保存されています。しばらくしてから、もう一度お試しください。

macos.social.join.needsupdate.body = この招待には、共有に対応した新しいバージョンのジャーナルが必要です。招待はこのデバイスに保存されたままなので、送り直してもらう必要はありません。ジャーナルをアップデートしたら、もう一度お試しください。

macos.social.join.needsupdate.title = ジャーナルはまだこの招待を開けません

macos.social.join.notready.body = ジャーナルはまだセットアップ中か復元中です。招待はこのデバイスに保存されたままなので、送り直してもらう必要はありません。ジャーナルで完了してから、もう一度お試しください。

macos.social.join.notready.title = ジャーナルの準備がまだできていません

macos.source.hours = { $count ->
   *[other] { $display }時間
}

macos.status.deliveredempty = ジャーナルへの最後の追加: { $relative } · 待機中のものはありません

macos.status.deliveredwaitingcount = { $count ->
   *[other] ジャーナルへの最後の追加: { $relative } · { $count }個が待機中
}

macos.status.footerattention = { $count ->
   *[other] すべてこのmacに残ります · 権限の確認が必要です · マイク{ $count }台
}

macos.status.footergranted = { $count ->
   *[other] すべてこのmacに残ります · 権限は許可済み · マイク{ $count }台
}

macos.status.neverempty = まだ何も追加されていません · 待機中のものはありません

macos.status.neverwaitingcount = { $count ->
   *[other] まだ何も追加されていません · { $count }個が待機中
}

macos.status.relinkwaiting = { $count ->
   *[other] 区間{ $count }個がこのmacで待機中です。同期を再開するには、ジャーナルの設定でもう一度リンクしてください。
}

macos.terminalcontinuityplan.status = ステータス{ $value0 }{ $slot0 }

macos.uicopy.allowbrowsershelp = システム設定で+をクリックし、solstoneを選んでから、「アプリを選択」をクリックしてください。{ $value0 }を追加し、「最初に尋ねる」ではなく「常に許可」を選んでください。

macos.uicopy.allowfirstsosolstonecantellwhichwebsiteawindo = 先に{ $value0 }を許可してください。ウィンドウにどのウェブサイトが表示されているかを、solstoneが判別できるようになります。{ $slot0 }{ $slot1 }

macos.uicopy.allowmorebrowsershelp = システム設定で、solstoneの横にあるⓘをクリックし、{ $value0 }がない場合は追加して、「最初に尋ねる」ではなく「常に許可」を選んでください。

macos.uicopy.and = { $value0 }{ $slot0 }と{ $slot1 }{ $value1 }

macos.uicopy.brave = Brave

macos.uicopy.cantfindthesolstoneapp = solstoneアプリが見つかりません

macos.uicopy.checkedinsafarichromeedgeandbravefirefoxother = 確認の対象は、Safari、Chrome、Edge、Braveと、バージョン162以降のFirefoxおよびFirefox Betaです。それより古いFirefox、Firefox Developer EditionとNightly、ZenやLibreWolfなどFirefoxをもとに作られたブラウザ、そのほかのブラウザ、Chrome、Edge、Braveのベータ版とプレビュー版、SafariからDockに追加したウェブアプリは、確認の対象になりません。これらを受け取りから外すには、除外するアプリに追加してください。タブやページを切り替えると、solstoneアプリは確認する間、画面の受け取りを少しの間止めます。除外するページの場合は、数秒間止めます。Chrome、Edge、Brave、Firefoxのウィンドウに2つのページが並んで表示されている間、solstoneはどのウェブサイトが表示されているかを判別できません。そのため、少したつと、ウィンドウの表示が1ページに戻るまで、そのブラウザはsolstoneアプリが画面から受け取るものから除外されます。Firefoxは、メインメニュー、Firefoxのパネル、タブのプレビュー、ブラウジングライブラリー、AIチャットボットのサイドバーのいずれかが開いている間も、solstoneアプリが画面から受け取るものから除外されます。別のウェブサイトのページの中に表示されているウェブサイトは認識されません。Chrome、Edge、Braveのサイドパネルまたはサイドバー、Firefoxの拡張機能のサイドバーで開いているウェブサイトも認識されません。除外したウェブサイトのタブのタイトルは、ブラウザのタブバーに表示されることがあります。最小化したブラウザのウィンドウの画像も、Dockに表示されることがあります。ウィンドウのタイトルが変わらないまま内容が変わるページ、または開いていた時間が0.5秒未満のページは、見落とされることがあります。また、Chrome、Edge、Braveでは、ページを離れたあとも数秒間、その画像が画面に残り、ジャーナルに入ることがあります。solstoneの拡張機能もこのリストを使います。Safariではこのアプリに付属する拡張機能が、ほかのブラウザではバージョン0.5.0以降の拡張機能が対象です。拡張機能で除外したウェブサイトはここに表示され、拡張機能で除外をやめたウェブサイトはこのリストから外れます。そのため、そのウェブサイトを表示しているSafari、Chrome、Edge、Brave、Firefoxのウィンドウは、画面としてもアクティビティとしても、再びジャーナルに入ります。拡張機能が古い場合は、拡張機能でもそのサイトを除外してください。除外しているウェブサイトが1つでもある間、Safariのピクチャインピクチャと、macOSに組み込まれたプレーヤーを使うほかのアプリのピクチャインピクチャは、solstoneアプリが画面から受け取るものから除外されます。Chrome、Edge、Braveのピクチャインピクチャは、そのブラウザのウィンドウとして扱われます。除外したウェブサイトのものを表示している間、そのブラウザはsolstoneアプリが画面から受け取るものから除外されます。Firefoxのピクチャインピクチャが開いている間は、何を表示していても、Firefoxはsolstoneアプリが画面から受け取るものから除外されます。

macos.uicopy.checkingfor = { $value0 }を確認しています…{ $slot0 }

macos.uicopy.chrome = Chrome

macos.uicopy.computersound = コンピューターの音

macos.uicopy.copythefulllinkfromyourchatandopenitagain = チャットからリンク全体をコピーして、もう一度開いてください。

macos.uicopy.edge = Edge

macos.uicopy.firefox = Firefox

macos.uicopy.leftoutofscreen = { $value0 }を画面から除外中{ $slot0 }→

macos.uicopy.microphoneandcomputersound = マイクとコンピューターの音

macos.uicopy.microphonepermissionnotgrantedscreenandcomput = マイクの権限が許可されていません。画面とコンピューターの音だけでも動作します。

macos.uicopy.microphonescreenandcomputersound = マイク、画面、コンピューターの音

macos.uicopy.microphoneunavailablescreenandcomputersoundar = マイクは利用できません。画面とコンピューターの音はオンになっています。

macos.uicopy.notconnectedyet = まだ接続していません

macos.uicopy.privatewindowsunchecked = solstoneは{ $value0 }のプライベートウィンドウを確認できないため、それらのウィンドウはジャーナルに入ります。

macos.uicopy.safariisleftoutofwhatthesolstoneapptakesinfro = Safariは、solstoneアプリが画面から受け取るものから除外されています

macos.uicopy.safarileftoutofscreen = Safariを画面から除外中 →

macos.uicopy.screenandaudiocouldntstartcheckpermissionsins = 画面と音声を開始できませんでした。設定で権限を確認してから、もう一度お試しください。

macos.uicopy.screenandaudiostoppedandcouldntstartagainonth = 画面と音声が停止し、自動で再開できませんでした。

macos.uicopy.screenandcomputersound = 画面とコンピューターの音

macos.uicopy.screenandcomputersoundunavailablemicrophoneis = 画面とコンピューターの音は利用できません。マイクはオンになっています。

macos.uicopy.solstonecantreadpageaddressesinrightnowsostay = 現在、solstoneは{ $value0 }のページのアドレスを読み取れません。読み取れるようになるまで、{ $value1 }はsolstoneが画面から受け取るものから除外されます。{ $slot0 }{ $slot1 }{ $slot2 }{ $slot3 }

macos.uicopy.sourceunavailableformat = { $unavailable }は利用できません。{ $running }は受け取り中です。

macos.uicopy.thingsneedattention.plural = { $count ->
   *[other] { $count }件の確認が必要です
}

macos.uicopy.thisjournallinkisntvalid = このジャーナルのリンクは無効です。

macos.uicopy.tochecksolstonereadstheaddressofthepageeachsa = 確認のため、solstoneは{ $value0 }を使って、Safari、Chrome、Edge、Brave、Firefoxの各ウィンドウに表示されているページのアドレスを読み取り、このmac上でこのリストと照合します。ブラウザのアドレスをオフにしない限り、そのアドレスはアクティビティに入ります。Firefoxでアドレスを読み取ると、Firefox自体のアクセシビリティ機能がオンになります。この機能はメモリを少し多く使い、Firefoxを終了するまでオンのままです。{ $slot0 }

macos.uicopy.toleavewebsitesoutsolstoneneedssoitcanreadwhi = ウェブサイトを除外するには、{ $value0 }が必要です。solstoneが、Safari、Chrome、Edge、Brave、Firefoxの各ウィンドウに表示されているウェブサイトを読み取れるようにするためです。許可すると、アクティビティはブラウザのアドレスもジャーナルに追加します。ただし、除外するウェブサイトのアドレスは追加しません。アドレスは、アクティビティの設定でオフにできます。{ $slot0 }

macos.uicopy.turnedoffinsafari = Safariではオフです

macos.uicopy.untilitsallowedthesewebsitesarentkeptoutofyou = 許可するまで、これらのウェブサイトはジャーナルから除外されません。

macos.uicopy.websitesunchecked = solstoneは、{ $value0 }に除外するウェブサイトが表示されているかを確認できないため、そこで開いたものはジャーナルに入ります。

macos.uicopy.whileawebsiteyouleaveoutshowsinanysafarichrom = 除外するウェブサイトが、画面上のSafari、Chrome、Edge、Brave、Firefox（バージョン162以降）のいずれかのウィンドウに表示されている間は、そのウィンドウがほかのウィンドウの後ろにあっても、そのブラウザはsolstoneアプリが画面から受け取るものから除外されます。そのウェブサイトのタイトルとアドレスも、アクティビティに入りません。画面のほかの部分は、引き続きジャーナルに入ります。bank.comを除外すると、login.bank.comも除外されます。

macos.uicopy.withactivitycanaddbrowseraddressestoyourjourn = { $value0 }を許可すると、アクティビティは、ブラウザのアドレスと、画面収録が利用できないときのウィンドウのタイトルを、ジャーナルに追加できます。除外するウェブサイトがないかブラウザを確認するときも、この設定のオン、オフにかかわらず、同じアクセス権を使います。{ $slot0 }

macos.unknownjournalnotice.relink = もう一度ペアリング

macos.updatecontroller.theupdatercouldntstart = アップデーターを起動できませんでした。

macos.updatecontroller.theupdatesystemcouldntbeprepared = アップデートのしくみを準備できませんでした。

macos.updates.adownloadisalreadyinprogress = すでにダウンロードが進行中です

macos.updates.adownloadisfinishingup = ダウンロードの仕上げをしています

macos.updates.aninstallhandoffisalreadyinprogress = すでにインストーラーへの受け渡しが進行中です

macos.updates.anupdateneedsachoicefirst = 先に、アップデートについての選択が必要です

macos.updates.automaticchecksareoffyoucanstill = 自動での確認はオフです。手動で確認することはできます。

macos.updates.checkingforupdates = アップデートを確認しています

macos.updates.chooseupdatesinthejournalapps = journalアプリのサイドバーで「アップデート」を選んでください。

macos.updates.debugreleasenotes130 = ### 追加{ $ws }- 画面の解析を、すべて自分のApple Silicon搭載Macで実行できるようになりました。設定でデバイス上のオプションを選ぶと、その処理はローカルで実行され、それらの画面の画像に関するものがクラウドのプロバイダーに送られることはありません。この機能は自分でオンにした場合にのみ動作し、今のところ画像認識だけに対応しています。16 GB以上のメモリを搭載したMacが必要です。初めてオンにしたときに、モデルを1回だけダウンロードします。{ $ws }- ジャーナルに確認が必要なことがあると、メニューバーに表示され、再起動やセットアップのための設定を開けるようになりました。{ $ws }- 何も別にインストールしなくても、AnthropicまたはOpenAIのアカウントでsolstoneを使えるようになりました。設定でプロバイダーをオンにしてキーを貼り付けると、必要なものはsolstoneが自動でインストールします。{ $ws2 }### 変更{ $ws }- タイムライン画面を作り直しました。どのウィンドウの幅にも収まり、各項目がどこから来たかをその日へのリンクとともに示し、新しい日がまとまるとその場で更新されます。{ $ws }- 長いToDoリストの読み込みが速くなりました。最初にリスト全体を表示する代わりに、内容を絞った画面と「さらに表示」を表示します。{ $ws }- スマートフォンのペアリングがより確実になりました。また、メニューの一時停止の表示が「一時停止中 - 残り8分」になり、solstoneが再開するまでの残り時間がはっきりわかるようになりました。{ $ws2 }### 修正{ $ws }- ジャーナルにある、再生できなかった動画と音声が正しく再生されるようになりました。まれに再生できないファイルが残る場合は、よりわかりやすいメッセージが表示されます。{ $ws }- 発話の密な部分で、文字起こしが完全に失敗することがありました。今は自動で回復し、失敗した区間は、何も示さずに消える代わりに表示されます。{ $ws }- コールドスタート時にページの読み込みがときどき止まる問題と、1.2.1で一時停止とエラーのメニューバーアイコンから太陽が消えていた問題を、どちらも解消しました。あわせて、内部の安定性も改善しました。

macos.updates.debugstate = デバッグ状態

macos.updates.deferredwillcontinueafterjournalsetup = 延期しました。ジャーナルのセットアップのあとに続けます。

macos.updates.deferredwillcontinueafteryourjournalis = 延期しました。ジャーナルの準備ができたら続けます。

macos.updates.downloadcomplete = ダウンロードが完了し、{ $finalizingsuffix }。

macos.updates.downloaded = { $received }をダウンロードしました。

macos.updates.downloading = { $version }をダウンロードしています

macos.updates.downloadinganupdateinthebackground = アップデートをバックグラウンドでダウンロードしています…

macos.updates.downloadinginthebackground = { $version }をバックグラウンドでダウンロードしています…

macos.updates.enableautomaticchecks = 自動での確認をオンにする

macos.updates.finalizing = 最終処理中です

macos.updates.finishingupinthebackground = { $version }の仕上げをバックグラウンドで行っています…

macos.updates.finishingupinthebackground2 = 仕上げをバックグラウンドで行っています…

macos.updates.installandrestart = インストールして{ $value }を再起動

macos.updates.installing = { $version }をインストールしています

macos.updates.ishandingofftotheinstaller = { $value }はインストーラーに処理を渡しています。

macos.updates.isreadytodownload = { $value } { $version }をダウンロードできます。

macos.updates.isreadywhenyouare = { $value } { $version }は、いつでもインストールできます

macos.updates.itllbeappliedthenexttime = 次に{ $value }を終了して開き直すと適用されます。

macos.updates.journalupdatehelp = ジャーナルのアップデートのヘルプ

macos.updates.lastchecked = 最終確認: { $relative }

macos.updates.lastcheckedcheckfailed = 最終確認: { $relative } · 確認できませんでした

macos.updates.lastcheckednoupdatefound = 最終確認: { $relative } · アップデートは見つかりませんでした

macos.updates.lastcheckedversionfound = 最終確認: { $relative } · バージョン{ $version }が見つかりました

macos.updates.lastcheckedversionreadytoinstall = 最終確認: { $relative } · バージョン{ $version }をインストールできます

macos.updates.launcherror = このジャーナルのjournalアプリを開けませんでした。ジャーナルのアップデートのヘルプに従ってください。

macos.updates.launcherror2 = journalアプリを開けませんでした。ジャーナルのアップデートのヘルプに従ってください。

macos.updates.lookingforthelatestversionnow = 最新バージョンを探しています。

macos.updates.nousagedataiseversentupdate = アップデートの確認では、updates.solstone.appから署名付きのアップデートファイルを取得します。どのウェブサイトを開いたときとも同じように、通常のサーバーログが残ります。使用状況データは送信されません。

macos.updates.ofdownloaded = { $total }中{ $received }をダウンロードしました。

macos.updates.pairedjournal = ペアリング済みのジャーナル: { $value }

macos.updates.preparingthedownloadedupdate = ダウンロードしたアップデートを準備しています

macos.updates.readytoinstall = { $version }をインストールできます

macos.updates.readytoinstallv = v{ $version }をインストールできます

macos.updates.restarttoinstall = { $value }を再起動してインストール

macos.updates.retrying = 再試行しています…

macos.updates.solstoneandyourjournalupdateseparatelytheir = solstoneとジャーナルは別々にアップデートされます。バージョン番号は異なることがあります。

macos.updates.theupdateisdownloadedandreadywhen = アップデートはダウンロード済みで、いつでもインストールできます。{ $restartexplanation }

macos.updates.theupdateisdownloadedandwillinstall = アップデートはダウンロード済みで、{ $value }が再び起動したときにインストールされます。{ $restartexplanation }

macos.updates.thisbuildcantcheckforupdates = このビルドは自動ではアップデートを確認できません。{ $host }から最新版をダウンロードしてください。

macos.updates.updatechecksarentrunningrightnow = 現在、アップデートの確認は実行されていません

macos.updates.updatesareunavailableinthisbuild = このビルドでは、アップデートは利用できません

macos.updates.updatesunavailable = アップデートは利用できません

macos.updates.updateyourjournalonthecomputerthat = ジャーナルを実行しているコンピューターで、ジャーナルをアップデートしてください。

macos.updates.versionisavailable = バージョン{ $version }を利用できます

macos.updates.waitingfortheupdatertofinish = アップデーターの完了を待っています

macos.updates.wecouldntcheckrightnow = 現在、確認できません。

macos.updates.wecouldntcheckrightnowversion = 現在、確認できません。以前の確認で、バージョン{ $version }が見つかっています。

macos.updates.willletyouknowwhentheupdate = アップデートをインストールできるようになると、{ $value }がお知らせします。

macos.updatescopy.anupdatehasbeenreadyforafewdaysrestarttheappn = アップデートの準備ができてから数日たっています。今すぐ{ $value0 }アプリを再起動してインストールするか、「あとで」を選んでください。{ $value1 }{ $slot0 }{ $slot1 }{ $slot2 }

macos.updatescopy.deferredupdate = 延期したアップデート

macos.updatescopy.deferredupdate2 = 延期したアップデート（{ $value0 }）{ $slot0 }

macos.updatescopy.intakewillpausewhilethesolstoneapprestarts = solstoneアプリの再起動中は、受け取りが一時停止します。

macos.updatescopy.iswaitingtoinstall = { $value0 }{ $slot0 }{ $value1 }はインストールを待っています{ $slot1 }

macos.updatescopy.journalunavailablewhileapprestarts = { $name }アプリの再起動中は、ジャーナルは利用できません。

macos.updatescopy.later = あとで

macos.version.journalunknown = ジャーナルのバージョン不明

macos.version.lastknown = { $version }（最後に確認できたもの）

macos.version.unknown = 不明

macos.screenshot.tileprogress = { $count ->
   *[other] { $total }枚中{ $done }枚が完了
}
