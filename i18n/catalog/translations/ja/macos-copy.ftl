macos.accessibility.downloadaction = { $name }、{ $action }

macos.accessibility.downloadrow = { $name }、{ $detail }

macos.accessibility.privatewindowskept = Safari、Chrome、Edge、Braveのプライベートウィンドウはジャーナルに入りません

macos.accessibility.privatewindowsnotworking = Safari、Chrome、Edge、Braveの確認が機能していないため、これらのブラウザのプライベートウィンドウがジャーナルに入ります

macos.accessibility.removeitem = { $name }を外す

macos.addmore.import.browseall = ジャーナルのすべてのインポート機能を見る

macos.addmore.import.browseall.sub = 日記アプリ、メモ、AIチャット、ブログ、ワークアウトとからだのデータ、カレンダー、音声

macos.addmore.import.fallback = ほかのアプリのガイド付きインポート機能を見るには、ジャーナルを開いてください。

macos.addmore.import.file.sub = PDF、音声、画像、メモ、またはアプリのエクスポート

macos.addmore.import.file.title = このmacからファイルをインポート

macos.addmore.import.includes = { $name }を含む

macos.addmore.journal.fallback = メールとそのほかの同期は、ジャーナルで直接管理してください。

macos.addmore.journal.loading = ジャーナルのソースを読み込んでいます…

macos.addmore.journal.notready = ジャーナルの同期を追加するには、「ジャーナル」でこのmacの接続を完了してください。

macos.addmore.journal.opensources = ジャーナルでソース画面を開く

macos.addmore.journal.unpaired = メール、AIチャット、ほかのアプリからのインポートには、ジャーナルが必要です。

macos.addmore.local.audio = マイクからの音とコンピューターの音

macos.addmore.local.browsers = 許可したサイトで見たページ

macos.addmore.local.claudecode = Claude Codeで入力した内容、その前の返答、各セッションの最後の返答

macos.addmore.local.codex = Codexで入力した内容、その前の返答、各セッションの最後の返答

macos.addmore.local.folders = 選んだフォルダの書類、メモ、文字起こし、画像

macos.addmore.local.obsidian = このmacの保管庫（Vault）にあるMarkdownのメモ

macos.addmore.local.photos = 写真ライブラリからジャーナルが選んだ写真

macos.addmore.local.screen = 画面に表示されているものとアクティビティ

macos.addmore.local.screenshots = このmacに保存されたスクリーンショット

macos.addmore.local.terminal = tmuxのセッション

macos.addmore.needsjournal = ジャーナルが必要です

macos.addmore.opensinjournal = ジャーナルで開きます

macos.addmore.other.usedon = 使用中: { $devices }

macos.addmore.search.a11y = ソース、アプリ、形式を検索

macos.addmore.search.clear = 検索をクリア

macos.addmore.search.empty = 一致するソースはありません

macos.addmore.search.emptydetail = 別のアプリ名か形式で試してください。

macos.addmore.search.placeholder = ソース、アプリ、形式を検索

macos.addmore.section.import = 別のアプリからインポート

macos.addmore.section.journal = ジャーナルに接続

macos.addmore.section.otherdevices = ほかのデバイスで利用できるもの

macos.addmore.section.thismac = このmac上

macos.addmore.setup = セットアップ

macos.appplacementrepair.installandreopen = インストールして開き直す

macos.appplacementrepair.installsolstoneinapplications = 「アプリケーション」フォルダにsolstoneをインストール

macos.appplacementrepair.movesolstoneapptoapplicationsinfinderthenopen = Finderでsolstone.appを「アプリケーション」フォルダへ移動し、そこから開いてください。

macos.appplacementrepair.openapplications = 「アプリケーション」フォルダを開く

macos.appplacementrepair.solstonecouldntmoveitself = solstone自身では移動できませんでした

macos.appplacementrepair.solstoneisrunningfromalocationitmightnotfinda = solstoneは、次の起動時に見つからない可能性がある場所で実行されています。そのため、macOSが画面収録の権限を覚えていないことがあります。確実な場所である「アプリケーション」フォルダにsolstoneをインストールしてください。インストール後に再び開きます。

macos.audio.recovered = { $count ->
   *[other] { $names }は一度途切れましたが、戻りました。この区間の一部が欠けている可能性があります。
}

macos.audio.recovering = { $count ->
   *[other] 現在、{ $names }の音が届いていません。solstoneアプリが自動で再試行しています。
}

macos.browser.held = 保留中

macos.browser.hoursago = { $count ->
   *[other] { $count }時間前
}

macos.browser.leftoutspoken = { $count ->
   *[other] { $names }は、solstoneアプリが画面から受け取る内容から除外されています
}

macos.browser.yesterday = 昨日

macos.capture.alldisplays = すべてのディスプレイの接続が切れました

macos.capture.audiooutput = 音声出力の作成に失敗しました

macos.capture.directory = 区間ディレクトリの作成に失敗しました: { $error }

macos.capture.filter = ディスプレイ{ $display }のSCContentFilterがありません

macos.capture.finishedaudio = この区間は音声の受け付けを終えました。

macos.capture.newsegment = 新しい区間の開始に失敗しました: { $error }

macos.capture.nodisplays = 受け取りに使えるディスプレイがありません

macos.capture.notinitialized = 受け取り処理が初期化されていません

macos.capture.resume = { $trigger }のあとの再開に失敗しました: { $error }

macos.capture.resumepausedeadline = 一時停止の期限

macos.capture.resumeprotectedvideocleared = 保護された動画の終了

macos.capture.resumerecovery = 復旧

macos.capture.resumeunlock = ロック解除

macos.capture.resumeuser = 手動操作

macos.capture.resumewake = スリープ解除

macos.capture.rotationtimeout = 区間の切り替えがタイムアウトしました

macos.capture.screenshot = ディスプレイ{ $display }のスクリーンショット処理の作成に失敗しました

macos.companion.accessibility.add.detail = ブラウザを追加し、「最初に尋ねる」ではなく「常に許可」を選んでください。

macos.companion.accessibility.add.title = +をクリックし、solstoneを選んでから「アプリを選択」をクリック

macos.companion.accessibility.allowed.title = ブラウザへのアクセスは許可されています

macos.companion.accessibility.browsers.detail = solstoneの横のⓘをクリックし、足りないブラウザを追加して、「最初に尋ねる」ではなく「常に許可」を選んでください。

macos.companion.accessibility.browsers.title = { $browsers }を「常に許可」に設定

macos.companion.accessibility.drag.detail = solstoneがすでに「{ $list }」にある場合はオンにし、ない場合はそこにドロップしてください。

macos.companion.accessibility.drag.title = 上のリストにsolstoneをドラッグ

macos.companion.accessibility.legacy.allowed.title = { $list }は許可されています

macos.companion.automation.title = solstoneの下の「メモ」をオンにする

macos.companion.back = solstoneに戻る

macos.companion.browser.allowed.a11y = { $browser }、許可済み

macos.companion.browser.pending.a11y = { $browser }、まだ許可されていません

macos.companion.continue.detail = 続けるには、solstoneに戻ってください。

macos.companion.copyapppath = アプリのパスをコピー

macos.companion.copyapppath.hint = アプリの選択画面で⇧⌘Gを押し、ペーストしてください。

macos.companion.dragchip.a11y = 上のリストにsolstoneをドラッグ

macos.companion.dragchip.hint = 上にドラッグ

macos.companion.files.title = solstoneの下にある使いたいフォルダをオンにする

macos.companion.mic.allowed.title = マイクは許可されています

macos.companion.mic.title = 「マイク」でsolstoneをオンにする

macos.companion.photos.allowed.title = 写真へのアクセスは許可されています

macos.companion.photos.title = 「写真」でsolstoneに「フルアクセス」を許可

macos.companion.reopensolstone = solstoneを開き直す

macos.companion.returntosolstone = solstoneに戻る

macos.companion.screen.allowed.detail = 画面に表示されているものがジャーナルに入るように、solstoneを開き直してください。

macos.companion.screen.allowed.detail.screenoff = 動画配信のウェブサイトでも一時停止できるように、solstoneを開き直してください。画面の受け取りは始まりません。

macos.companion.screen.allowed.title = 画面収録は許可されています

macos.companion.screen.drag.detail = solstoneがすでに「画面収録とシステムオーディオ録音」にある場合はオンにし、ない場合はそこにドロップしてください。

macos.companion.screen.drag.title = 上側のリストにsolstoneをドラッグ

macos.companion.screen.picker.detail = solstoneがまだリストにない場合は、上側の+を使ってください。

macos.companion.screen.picker.title = 上側のリストでsolstoneをオンにする

macos.companion.systemaudio.allowed.title = コンピューターの音は許可されています

macos.companion.systemaudio.drag.detail = solstoneがすでに「システムオーディオ録音のみ」にある場合はオンにし、ない場合はそこにドロップしてください。

macos.companion.systemaudio.drag.title = 下側のリストにsolstoneをドラッグ

macos.companion.systemaudio.picker.detail = solstoneがまだリストにない場合は、下側の+を使ってください。

macos.companion.systemaudio.picker.title = 下側のリストでsolstoneをオンにする

macos.connection.samemac = このmacのジャーナルに接続済み

macos.connection.throughjournal = 同期はジャーナル経由で接続できます

macos.copy.accessibilitycaution = 診断情報をコピーできませんでした

macos.copy.accessibilityexplanation = マイク

macos.copy.addto = { $browser }に追加

macos.copy.audiosourcemicrophone = マイク

macos.copy.browsers = ブラウザ · { $brands }

macos.copy.connectednowlastpage = 接続中 · 最後のページ: { $relative }

macos.copy.connectedto = { $mark }に接続済み

macos.copy.couldntopenthestorepagein = { $browser }でストアのページを開けませんでした。

macos.copy.couldntrepair = 修復できませんでした: { $reason }

macos.copy.createjournalonthismac = このmacに新しいジャーナルを作成

macos.copy.descriptionparagraph1 = 診断情報をコピー

macos.copy.diagnosticsbrowsersetuplabel = ブラウザのセットアップ

macos.copy.diagnosticsbrowsersseenlabel = 検出したブラウザ

macos.copy.error = エラー: { $message } →

macos.copy.errorinvalidaddress = bank.comのようなウェブサイトのアドレスを入力してください。

macos.copy.errorlimitreached = 除外できるウェブサイトは200件までです。

macos.copy.errorloginitem = お使いのmacで「ログイン時に開く」を変更できませんでした。スイッチを使って、もう一度お試しください。

macos.copy.errorsaveconfig = その変更を保存できませんでした。もう一度お試しください。
macos.copy.errorsavesourceretrying = { $source }の直前の変更を保存できませんでした。solstoneアプリが自動で再試行を続けます。

macos.copy.input = 入力{ $number }、{ $label }

macos.copy.input2 = 入力{ $number }

macos.copy.journaladdressestriedlabel = 試したアドレス

macos.copy.journalappdownload = journalアプリをダウンロード

macos.copy.journalconnectedthroughlabel = 接続経路

macos.copy.journalconnectedthroughrelay = リレー

macos.copy.journalmarkconfirmaction = ジャーナルのしるしを確認

macos.copy.journalmarkconfirmedline = これが自分のジャーナルです

macos.copy.journalmarkconfirmsubtext = ジャーナルのネットワーク画面にも、これと同じしるしが表示されます。完全に一致するはずです。

macos.copy.journalmarkheld = ジャーナルのしるしの確認を待っています

macos.copy.journalmarkheldcaption = 確認するまで、待機中のものはジャーナルに入りません。

macos.copy.journalmarkmismatchbody = マイクをオンにする

macos.copy.journalmarkmismatchfreshlink = 新しいリンクを取得

macos.copy.journalmarkmismatchsupport = support@solstone.appにメールを送る

macos.copy.journalmarkmismatchtitle = マイクは、オンにするまでオフのままです。オンにしたものはジャーナルに入ります。

macos.copy.journalmarkunverifiedbody = セットアップの進行状況を保存できませんでした。

macos.copy.journalmodeanothermachinelabel = 別のデバイス

macos.copy.journalmodethismaclabel = このmac

macos.copy.journalwindowerror = ジャーナルを読み込めませんでした

macos.copy.lastpage = 最後のページ: { $relative }

macos.copy.lastseen = 最後に確認: { $relative }

macos.copy.limitsdisclosure = 診断情報をクリップボードにコピーしました

macos.copy.linkingagaintakesapairinglinkget = もう一度リンクするには、ペアリングリンクが必要です。ジャーナルのネットワーク画面で取得し、下に貼り付けてください。

macos.copy.menubara11yawaitingmarkconfirmation = solstone · ジャーナルのしるしを確認してください

macos.copy.menubara11yerror = solstone · エラー

macos.copy.menubara11yjournalsetupneeded = solstone · ジャーナルのセットアップが必要です

macos.copy.menubara11yneedsattention = solstone · 確認が必要です

macos.copy.menubara11yobservingconnected = solstone · オン、接続済み

macos.copy.menubara11yobservingsavedlocally = solstone · オン、ローカルに保存済み

macos.copy.menubara11yobservingsyncpaused = solstone · オン、同期は一時停止中

macos.copy.menubara11ypaused = solstone · 一時停止中

macos.copy.menubara11ypermissionsneeded = solstone · 権限が必要です

macos.copy.menubara11ystarting = solstone · 起動中

macos.copy.menubara11ywaitingforjournal = solstone · ジャーナルを待っています

macos.copy.menubarawaitingmarkconfirmation = オン · ジャーナルのしるしを確認 →

macos.copy.menubarbrowsersnoneyet = ブラウザ · まだありません

macos.copy.menubarbrowserspaused = ブラウザ · solstoneは一時停止中

macos.copy.menubarlocalonlysetupjournal = オン · ジャーナルをセットアップ →

macos.copy.menubarnosourceopensettings = 権限の許可を待っています · 権限画面を開く →

macos.copy.menubarobservationwedgeopensettings = 確認が必要です · 設定を開く →

macos.copy.menubarobservingconnected = オン、接続済み

macos.copy.menubarobservingofflinesavedlocally = オン、オフライン（ローカルに保存済み） →

macos.copy.menubarsourcesoffopensettings = すべてのソースがオフです · ソース画面を開く →

macos.copy.menubarsourcesoffopensettings2 = 両方のソースがオフです · ソース画面を開く →

macos.copy.menubarsyncpaused = オン、同期は一時停止中

macos.copy.microphonealwayscallmode = 「常に」に設定すると、このヘッドセットは通話モードのままになり、ヘッドセットから聞こえる音はすべて電話の通話のような音になります。

macos.copy.microphoneinputschanged = このインターフェイスの入力が変わりました。ジャーナルに使う入力を選んでください。

macos.copy.microphonelayoutunavailable = このインターフェイスの入力を読み取れません。

macos.copy.microphonemodehelp = Bluetoothヘッドセットは、マイクを使っている間は音質が下がります。そのためデフォルトでは、通話アプリなど別のアプリがすでにマイクを使っている間だけ、そのマイクの音がジャーナルに入ります。

macos.copy.microphonemodewheninuse = 別のアプリが使っているとき

macos.copy.microphoneneedschoice = このインターフェイスには入力が3つ以上あります。ジャーナルに使う入力を選んでください。

macos.copy.microphonesemptyaccessdescription = 権限画面でマイクへのアクセスを確認してください。

macos.copy.microphonesemptyconnectdescription = マイクを接続してください。Bluetoothの場合は、システム設定で接続されていることを確認してください。

macos.copy.microphonesemptyopenpermissions = 権限画面を開く

macos.copy.microphonesemptyopensound = サウンド設定を開く

macos.copy.microphonesemptytitle = 利用できるマイクがありません

macos.copy.microphoneslistcaption = オンになっているマイクの音は、すべてジャーナルに入ります。

macos.copy.on = オン · { $host }

macos.copy.pairingdisconnectconfirm = このmacとジャーナルの接続を解除しますか？ ジャーナルにはすべて残ります。いつでももう一度ペアリングできます。

macos.copy.pairingjournalupdate = このmacは引き続きペアリング済みです。ジャーナルを実行しているコンピューターで、ジャーナルをアップデートしてください。そのあと、ジャーナルのネットワーク画面を開き、プライベートネットワークがオンであることを確認してください。

macos.copy.pairingsavefailed = ペアリングはできましたが、このmacに保存できませんでした。もう一度お試しください。

macos.copy.permissionsopenaction = 権限画面を開く →

macos.copy.profiles.native = { $slot2 }{ $value0 }{ $slot0 }·{ $slot1 }プロファイル{ $value1 }個

macos.copy.requestsendedearlycount = { $count ->
   *[other] ジャーナルが{ $count }件のリクエストを途中で終了しました · 最後: { $last }
}

macos.copy.requeststurnedawaycount = { $count ->
   *[other] ジャーナルが上限に達し、{ $count }件のリクエストを受け付けませんでした · 最後: { $last }
}

macos.copy.samemachinelinkalreadylinked = すでにこのmacのジャーナルにリンクされています。

macos.copy.samemachinelinkcredentialsunavailable = このmacは保存済みの接続を読み取れなかったため、まだリンクできません。もう一度試すか、solstoneを再起動してください。

macos.copy.samemachinelinkotherjournal = このmacは、すでに別のデバイスのジャーナルとペアリングされています。

macos.copy.samemachinelinkrefused = このmacのジャーナルは、リンクのリクエストを受け付けませんでした。もう一度試すか、ジャーナルのネットワーク画面で取得したペアリングリンクを下に貼り付けてください。

macos.copy.samemachinelinkunexpected = このmacのジャーナルから、solstoneアプリでは使えない応答が返ってきました。もう一度試すか、ジャーナルのネットワーク画面で取得したペアリングリンクを下に貼り付けてください。

macos.copy.samemachinelinkunfinished = リンクが完了しませんでした。もう一度お試しください。

macos.copy.samemachinelinkunreachable = このmacのジャーナルに接続できませんでした。journalアプリが開いていることを確認してから、もう一度お試しください。

macos.copy.screenintakecouldnotstart = 受け取りを開始できなかった画面があります。設定を開いてください。

macos.copy.screenintakestopped = 画像が届いていない画面があります。設定を開いてください。

macos.copy.settingsattentionjournal = ジャーナルのセットアップが必要です

macos.copy.settingsattentionpermissions = 権限が必要です

macos.copy.settingsattentionprivatewindows = Safari、Chrome、Edge、Braveのプライベートウィンドウを確認できません

macos.copy.settingsattentionupdateavailable = アップデートがあります

macos.copy.settingsattentionupdatecheckfailed = アップデートを確認できませんでした

macos.copy.settingsdiagnosticsappversion = アプリのバージョン

macos.copy.settingsdiagnosticscheckedat = 確認日時

macos.copy.settingsdiagnosticshide = 診断情報を非表示にする

macos.copy.settingsdiagnosticsingestreason = ジャーナルの受け取り

macos.copy.settingsdiagnosticsingestroute = ジャーナルの受け取り先アドレス

macos.copy.settingsdiagnosticsintro = トラブルシューティング用の短い要約です。

macos.copy.settingsdiagnosticsjournallink = ジャーナルのリンク

macos.copy.settingsdiagnosticslastjournalconnection = ジャーナルとの最後の接続

macos.copy.settingsdiagnosticsnoconnection = まだ接続していません

macos.copy.settingsdiagnosticsnolinkrefusals = 受け付けられなかったものも、途中で終了したものもありません

macos.copy.settingsdiagnosticsnorecentcodes = 最近の状態コードはありません

macos.copy.settingsdiagnosticsrecentstatecodes = 最近の状態コード

macos.copy.settingsdiagnosticsshow = 診断情報を表示

macos.copy.settingslastdeliverylabel = ジャーナルへの最後の追加

macos.copy.settingslastdeliverynever = まだ何も追加されていません

macos.copy.settingslocaljournalfoundexisting = このmacに既存のジャーナルが見つかりました

macos.copy.settingslocaljournalinstallexisting = オンラインに戻すには、journalアプリをインストールしてください

macos.copy.settingslocaljournalopenexisting = オンラインに戻すには、journalアプリを開いてください

macos.copy.settingslogexportaction = 最近のログを表示

macos.copy.settingslogexportempty = 過去24時間のログはありません

macos.copy.settingslogexportfailed = 最近のログを読み取れませんでした

macos.copy.settingslogexportintro = このmacのsolstoneのログを、最大で過去24時間分読み取ります。必要な場合は、コピーを保存してください。

macos.copy.settingslogexportpartial = 一部のログを読み取れませんでした

macos.copy.settingslogexportpreviewsubset = 最新の%d件を表示しています（全%d件）。保存すると、すべての項目が書き出されます。

macos.copy.settingslogexportworking = 最近のログを読み取っています…

macos.copy.settingslogexportwritefailed = コピーを保存できませんでした

macos.copy.settingsnextcheckstatus = 次: 状態を確認 →

macos.copy.settingsnextconnectjournal = 次: ジャーナルを接続 →

macos.copy.settingsnextgrantpermissions = 次: 権限を許可 →

macos.copy.settingsobservationattention = 確認が必要です

macos.copy.settingsobservationerror = 問題が発生しています

macos.copy.settingsobservationnojournal = オン · ジャーナルなし

macos.copy.settingsobservationnotreaching = オン · ジャーナルに接続できていません

macos.copy.settingsobservationobserving = オン · ジャーナルに接続できています

macos.copy.settingsobservationprotectedvideo = 保護された動画のため一時停止中

macos.copy.settingsobservationsavedlocally = オン · このmacに保存済み、現在ジャーナルに接続できません

macos.copy.settingspermissionscheckstatus = 状態を確認 →

macos.copy.settingspermissionsenablemicrophone = マイクをオンにする

macos.copy.settingspermissionsenablescreenrecording = 画面収録をオンにする →

macos.copy.settingspermissionsenablesystemaudio = コンピューターの音をオンにする

macos.copy.settingspermissionslivenotrunning = 許可済み、現在はオンになっていません

macos.copy.settingspermissionsliveoffhint = ソース画面でオフになっています。

macos.copy.settingspermissionsliveonhint = いつでもすべてを一時停止できます。

macos.copy.settingspermissionslivepausedactivityhint = このアプリが一時停止中の間は、アクティビティだけがジャーナルに入ります。

macos.copy.settingspermissionslivepausedhint = 一時停止中は、このアプリからジャーナルに新しく入るものはありません。

macos.copy.settingspermissionsmicdenied = マイクへのアクセスがオフです。許可を求める表示を見逃したか、許可しなかった場合は、システム設定でsolstoneをオンにしてください。

macos.copy.settingspermissionsmicrestricted = このmacがマイクへのアクセスを制限しています。

macos.copy.settingspermissionsmicrophonebreadcrumb = システム設定 › プライバシーとセキュリティ › マイク

macos.copy.settingspermissionsopensystemsettings = システム設定を開く →

macos.copy.settingspermissionsscreenexplainer = 共有したものがジャーナルに入るように、許可してください。

macos.copy.settingspermissionsscreenrecordingbreadcrumb = システム設定 › プライバシーとセキュリティ › 画面収録とシステムオーディオ録音

macos.copy.settingspermissionsscreenrecordingresethint = solstoneがすでに「アプリケーション」フォルダにあるのに、「画面収録とシステムオーディオ録音」に表示されない場合は、古いsolstoneの項目があれば外してから、もう一度画面収録をオンにしてください。

macos.copy.settingspermissionsscreenreopen = すでにオンにしましたか？ solstoneを開き直す

macos.copy.settingspermissionsscreenwaiting = システム設定でsolstoneがオンになるのを待っています…

macos.copy.settingspermissionssystemaudiodenied = コンピューターの音は、システム設定でオフになっています。「システムオーディオ録音のみ」でsolstoneを許可してください。

macos.copy.settingspermissionssystemaudioexplainer = macが再生する音がジャーナルに入るように、許可してください。

macos.copy.settingsprereqpermissions = 権限の許可も必要です →

macos.copy.settingssetupgrouptitle = セットアップの確認

macos.copy.settingssetupjournalappaction = ジャーナルの設定を開く →

macos.copy.settingssetupjournalapplabel = journalアプリ

macos.copy.settingssetupjournalappneedsattention = 未インストール

macos.copy.settingssetupjournallinkaction = ジャーナルを接続 →

macos.copy.settingssetupjournallinkneedsattention = 未リンク

macos.copy.settingssetupscreenrecordingaction = アクセスを許可 →

macos.copy.settingssetupscreenrecordinglabel = 画面収録

macos.copy.settingssetupsharedcouldnotcheck = 確認できませんでした

macos.copy.settingssetupsharednotgranted = 未許可

macos.copy.settingssetupsharednotrequired = このmacでは不要

macos.copy.settingssetupsolappaction = 「アプリケーション」フォルダを開く →

macos.copy.settingssetupsolapplabel = solstoneアプリ

macos.copy.settingssetupsolappneedsattention = 移動が必要です

macos.copy.settingssetupsolappready = 「アプリケーション」フォルダにあります

macos.copy.settingssetupverdictready = セットアップは完了しています

macos.copy.settingssetupverdictunavailable = セットアップの一部を確認できません

macos.copy.settingstryagaininflight = 再試行しています…

macos.copy.setupacknowledgementfailed = ジャーナルに応答が届きませんでした。もう一度お試しください。

macos.copy.setupaudioexplainer = マイクとコンピューターの音は、オンにするまでオフのままです。オンにしたものはジャーナルに入ります。

macos.copy.setupaudioturnon = 音声をオンにする

macos.copy.setupconnectedexplanation = このmacのsolstoneアプリとジャーナルは接続されています。オンにしたものはジャーナルに入ります。

macos.copy.setupconnectjournalchoice = すでにあるジャーナルに接続

macos.copy.setupconnecttoyourjournal = ジャーナルに接続

macos.copy.setupcouldntfinish = セットアップを完了できませんでした。もう一度お試しください。

macos.copy.setupcouldntinstalljournalapp = 「アプリケーション」フォルダにjournalアプリをインストールできませんでした。ダウンロードして「アプリケーション」フォルダにドラッグし、macから求められたら管理者の名前とパスワードを入力してください。その後、もう一度お試しください。

macos.copy.setupcouldntreachyourjournal = ジャーナルに接続できませんでした。もう一度お試しください。

macos.copy.setupcouldntverifymark = ジャーナルのしるしを検証できませんでした。もう一度お試しください。

macos.copy.setupcreatejournalchoice = このmacにジャーナルを作成

macos.copy.setupjournalcardbody = solstoneアプリが受け取ったものは、すべてジャーナルに入ります。ジャーナルは、自分で選んだコンピューターにあります。

macos.copy.setupjournalstillbeingsetup = ジャーナルはまだセットアップ中です。

macos.copy.setupmicrophonestatusoff = マイクはオフ

macos.copy.setupmicrophonestatuson = マイクはオン

macos.copy.setupmicrophonestatuspaused = マイクは一時停止中

macos.copy.setupopeningyourjournal = ジャーナルを開いています…

macos.copy.setupopenthejournalapptocontinue = 続けるには、journalアプリを開いてください。

macos.copy.setupscreenandcomputersound = 画面とコンピューターの音

macos.copy.setupscreenexplainer = 画面が、使っているアプリとそのウィンドウのタイトルとともに、ジャーナルに入ります。オンにするまではオフのままです。

macos.copy.setupscreenheadline = 画面を共有

macos.copy.setupscreenleftout = 1Password、Bitwarden、そのほか設定の一覧にあるパスワードマネージャーのアプリは除外されますが、ブラウザ内のパスワードマネージャーは除外されません。

macos.copy.setupscreenshowshere = オンになると、ここに画面が表示されます。

macos.copy.setupscreenstatusoff = 画面はオフ

macos.copy.setupscreenstatuson = 画面はオン

macos.copy.setupscreenstatuspaused = 画面は一時停止中

macos.copy.setupscreenstorage = 共有したものは、自分のデバイスにあるジャーナルに入るまで、このmacに残ります。ジャーナルはいつも非公開で、自分だけのものです。

macos.copy.setupturnonscreen = 画面をオンにする

macos.copy.setupwelcomeheadline = solstoneへようこそ。

macos.copy.shortcuterrorcmdorctrl = commandキーかcontrolキーを、ほかのキーと組み合わせてください。

macos.copy.shortcuterrorconflict = このショートカットはmacosが使用しています。別のものを選んでください。

macos.copy.shortcuterrorunavailable = このショートカットは利用できません。別のものを選んでください。

macos.copy.shortcutmenurecovery = ショートカットは利用できません。別のものを選ぶには、設定を開いてください。

macos.copy.shortcutpermissionnote = macosの権限を追加で許可する必要はありません。

macos.copy.shortcutpress = ショートカットのキーを押してください

macos.copy.shortcutsectiondescription = どのアプリからでも一時停止、再開できます

macos.copy.shortcutsectiontitle = キーボードショートカット

macos.copy.shortcutset = ショートカットを設定

macos.copy.sourcesbrowsercannotstart = 現在、ブラウザのページの受け取りを開始できません。

macos.copy.sourcesbrowserdeliveryfailed = このmacに残しています。現在ジャーナルに接続できません

macos.copy.sourcesbrowserdiscardfailed = 破棄を完了できませんでした。残りはまだこのmacにあります。

macos.copy.sourcesbrowserdraining = ブラウザのページはオフです。ブラウザから新しく受け取るものはありません。オフにしても、すでにこのmacに残しているものが保留されることはありません。

macos.copy.sourcesbrowserfull = ブラウザから共有したものをこのmacに保存しておく領域が、いっぱいです。

macos.copy.sourcesbrowserheadlineready = オン · ブラウザのページのみ

macos.copy.sourcesbrowserheadlinewaiting = オン · ブラウザの接続を待っています

macos.copy.sourcesbrowserintakeoff = ブラウザのページはオフです。ブラウザから新しく受け取るものはありません。

macos.copy.sourcesbrowserlostandheld = ブラウザのページの一部は残せなかったため、ジャーナルに入りません。現在、ブラウザの新しいページは受け取っていません。

macos.copy.sourcesbrowserneedsappupdate = solstoneアプリのアップデートが必要です

macos.copy.sourcesbrowserneedsextupdate = 拡張機能のアップデートが必要です

macos.copy.sourcesbrowsernewerextension = ブラウザにあるsolstoneの拡張機能には、より新しいsolstoneアプリが必要です。アップデート画面を確認してください。

macos.copy.sourcesbrowserpaused = solstoneの拡張機能が続行する設定になっている場合を除き、solstoneアプリ全体と一緒に一時停止中です。一時停止しても、すでに受け取ったものが保留されることはありません。

macos.copy.sourcesbrowserregistrationbroken = ブラウザが、このmacのsolstoneアプリを見つけられません。

macos.copy.sourcesbrowsersafarioff = Safariではオフです。オンにするには、「機能拡張」でsolstoneにチェックを入れてください。

macos.copy.sourcesbrowsersafarion = Safariではオンです

macos.copy.sourcesbrowsersafarisettingsaction = Safariの設定を開く

macos.copy.sourcesbrowsersafarisettingsfailed = Safariの設定を開けませんでした。Safariで設定を開き、「機能拡張」を選んでください。

macos.copy.sourcesbrowsersafariunavailable = Safariのsolstoneの拡張機能を確認できません

macos.copy.sourcesbrowsersnohistory = まだ接続したブラウザはありません

macos.copy.sourcesbrowserstale = ブラウザのページの一部が、ジャーナルに入るのを1週間を超えて待っています。引き続き、このmacに残しています。

macos.copy.sourcesbrowserunknown = ブラウザの状態はまだわかりません。

macos.copy.sourcesgrantorchange = 下で許可するか、代わりにもう一方のソースをオンにしてください。

macos.copy.sourceshelp = ここでオンにしたものはジャーナルに入ります。

macos.copy.sourcesnone = すべてのソースがオフです

macos.copy.sourcesnone2 = 両方のソースがオフです

macos.copy.sourcesnonegranted = オンにしたものは、まだ許可されていません

macos.copy.sourcesnonereason = どれかをオンに戻すまで、新しく受け取るものはありません。ソースをオフにしても、すでにこのmacに残しているものが保留されることはありません。

macos.copy.sourcesnonereason2 = どちらかをオンに戻すまで、ジャーナルに入るものはありません。

macos.copy.sourcesopenaction = ソース画面を開く →

macos.copy.sourcesrestart = 今すぐ再起動

macos.copy.sourcesrestartready = 許可されました。画面に表示されているものがジャーナルに入るには、solstoneの再起動が必要です。

macos.copy.sourcesscreendenied = 画面の権限が許可されていません。マイクだけでも使えます。

macos.copy.sourcessegmentsexplainer = ここでオンにした画面と音声は、5分間の区間ごとにジャーナルに入ります。ジャーナルが受け取りを確認するまで、このmacで待機します。デフォルトでは、確認済みのローカルのコピーは削除されます。

macos.copy.sourcesunavailable = オンにしたソースが開始しませんでした

macos.copy.sourcesunavailablereason = デバイスが別のアプリで使用中か、取り外されている可能性があります。

macos.copy.stepof = 手順{ $n }/{ $m }

macos.copy.theappisntavailable = アプリは利用できません

macos.copy.theappsconnectioncouldntbe = アプリの接続を確認できませんでした

macos.copy.theappsfilescouldntbe = アプリのファイルを確認できませんでした

macos.copy.thebrowsersetupcouldntbechanged = ブラウザのセットアップを変更できませんでした

macos.copy.thesetupcouldntbechecked = セットアップを確認できませんでした

macos.copy.thismacissetupfora = このmacは{ $address }のジャーナル用にセットアップされているため、もう一度リンクするには、そのジャーナルのペアリングリンクが必要です。そのジャーナルのネットワーク画面で取得し、下に貼り付けてください。

macos.copy.tried = { $last }を試しました

macos.copy.triedand = { $value }と{ $last }を試しました

macos.desktopshellmodel.activitycouldntbesavedcheckfreespaceonthismac = アクティビティを保存できませんでした。このmacの空き容量を確認してください。

macos.desktopshellmodel.activityisstillon = アクティビティは引き続きオンです。

macos.desktopshellmodel.addthesolstoneextensiontoabrowseronthismac = このmacのブラウザにsolstoneの拡張機能を追加してください。

macos.desktopshellmodel.ascreencouldntstart = 受け取りを開始できなかった画面があります。

macos.desktopshellmodel.ascreenisntcomingthrough = 画像が届いていない画面があります。

macos.desktopshellmodel.audio = 音声

macos.desktopshellmodel.browserpagesstartonceyoupairthismacwithajourn = このmacをジャーナルとペアリングすると、ブラウザのページの受け取りが始まります。

macos.desktopshellmodel.checkforupdates = アップデートを確認…

macos.desktopshellmodel.chooseavaulttostart = 始めるには、保管庫（Vault）を選んでください。

macos.desktopshellmodel.computersoundisoffforthesolstoneapp = solstoneアプリでは、コンピューターの音がオフです。

macos.desktopshellmodel.confirmmarkcount = { $count ->
   *[other] しるしを確認 · { $count }件待機中
}

macos.desktopshellmodel.connected = 接続済み

macos.desktopshellmodel.goodafternoon = こんにちは

macos.desktopshellmodel.goodevening = こんばんは

macos.desktopshellmodel.goodmorning = おはようございます

macos.desktopshellmodel.hoursago.plural = { $count ->
   *[other] { $count }時間前
}

macos.desktopshellmodel.items.plural = { $count ->
   *[other] { $display }件
}

macos.desktopshellmodel.lessthanaminute = 1分未満

macos.desktopshellmodel.microphoneaccessisoffforthesolstoneapp = solstoneアプリのマイクへのアクセスがオフです。

macos.desktopshellmodel.minutes.plural = { $count ->
   *[other] { $display }分
}

macos.desktopshellmodel.needsattention = { $slot0 }{ $value0 }の確認が必要です

macos.desktopshellmodel.notes.plural = { $count ->
   *[other] メモ{ $display }件
}

macos.desktopshellmodel.nothingyet = まだありません

macos.desktopshellmodel.notreachingyourjournalrightnow = 現在ジャーナルに接続できません

macos.desktopshellmodel.offlinecount = { $count ->
   *[other] オフライン · { $count }件待機中
}

macos.desktopshellmodel.onthesitesyouallowthesolstoneextensiontakesin = 許可したサイトでは、solstoneの拡張機能がページのテキストとおおまかなレイアウトを受け取り、そのすべてがジャーナルに入ります。

macos.desktopshellmodel.opensettings = 設定を開く

macos.desktopshellmodel.pages.plural = { $count ->
   *[other] { $display }ページ
}

macos.desktopshellmodel.pairagain = もう一度ペアリング

macos.desktopshellmodel.pairagaincount = { $count ->
   *[other] もう一度ペアリング · { $count }件待機中
}

macos.desktopshellmodel.pausedlessthanaminuteleft = 一時停止中、残り1分未満

macos.desktopshellmodel.pauseduntilyouresume = 再開するまで一時停止中

macos.desktopshellmodel.photos.plural = { $count ->
   *[other] 写真{ $display }枚
}

macos.desktopshellmodel.readytosetup = セットアップできます

macos.desktopshellmodel.screenrecordingisoffforthesolstoneapp = solstoneアプリの画面収録がオフです。

macos.desktopshellmodel.settingup = セットアップ中

macos.desktopshellmodel.since = { $slot0 }{ $value0 }、{ $value1 }から

macos.desktopshellmodel.syncblocked = 現在、ジャーナルは新しい項目を受け付けていません

macos.desktopshellmodel.syncingcount = { $count ->
   *[other] { $count }件を同期中
}

macos.desktopshellmodel.syncinglinger = 同期中

macos.desktopshellmodel.syncpausedcount = { $count ->
   *[other] 同期は一時停止中 · { $count }件待機中
}

macos.desktopshellmodel.thesolstoneappneedscomputersoundaccess = solstoneアプリには、コンピューターの音へのアクセスが必要です。

macos.desktopshellmodel.thesolstoneappneedsmicrophoneaccess = solstoneアプリには、マイクへのアクセスが必要です。

macos.desktopshellmodel.thesolstoneappneedsscreenrecordingaccess = solstoneアプリには、画面収録へのアクセスが必要です。

macos.desktopshellmodel.thesolstoneapptakesinyourtmuxsessionsandallof = solstoneアプリがtmuxのセッションを受け取り、そのすべてがジャーナルに入ります。このmacにtmuxが必要です。このmacにSSHで接続したときも含めて、どのターミナルのセッションでも使えます。

macos.desktopshellmodel.tmuxisntinstalled = tmuxがインストールされていません。

macos.desktopshellmodel.turnitonanytime = いつでもオンにできます。

macos.desktopshellmodel.updateready = アップデートの準備完了 · 終了して開き直すとインストールされます

macos.desktopshellmodel.waitingcount = { $count ->
   *[other] { $count }件待機中
}

macos.desktopshellmodel.whilethisisonthesolstoneapptakesinsoundfromyo = オンの間、solstoneアプリはマイクからの音とmacが再生する音を受け取り、そのすべてがジャーナルに入ります。

macos.desktopshellmodel.whilethisisonthesolstoneapptakesinwhatsonyour = オンの間、solstoneアプリは画面に表示されているものと、どのアプリとウィンドウを使っているかを受け取り、そのすべてがジャーナルに入ります。

macos.desktopshellmodel.withactivity = アクティビティを含む

macos.desktopshellmodel.withcomputersound = コンピューターの音を含む

macos.desktopshellmodel.withcomputersoundandactivity = コンピューターの音とアクティビティを含む

macos.desktopshellmodel.yesterday = 昨日

macos.desktopshellviews.addmore = さらに追加

macos.desktopshellviews.addmoresources = さらに追加、ソース

macos.desktopshellviews.alreadyonhome = すでにホームにあります

macos.desktopshellviews.close = 閉じる

macos.desktopshellviews.home = ‹ ホーム

macos.desktopshellviews.home2 = ホーム

macos.desktopstatuspane.allcaughtup = すべて最新です

macos.desktopstatuspane.cantcheckwaiting = 現在、このデバイスで待機中のものを確認できません

macos.desktopstatuspane.confirmthemark = しるしを確認

macos.desktopstatuspane.connectajournal = ジャーナルを接続

macos.desktopstatuspane.connecting = 接続しています…

macos.desktopstatuspane.connection = 接続

macos.desktopstatuspane.everythingisinyour = すべてジャーナルに入っています

macos.desktopstatuspane.nothingwaitingtosync = 同期を待っているものはありません

macos.desktopstatuspane.onthisdevice = このデバイス上

macos.desktopstatuspane.remove = { $slot0 }{ $value0 }を削除しますか？

macos.desktopstatuspane.status = 状態

macos.desktopstatuspane.thisremovesthecopyonthisdevicesowhatyourjourn = このデバイス上のコピーを削除するため、ジャーナルが受け取らなかったものは、ジャーナルに届きません。

macos.desktopstatuspane.unwrittenremovefailed = このコピーをこのデバイスから削除できませんでした。もう一度お試しください。

macos.desktopstatuspane.waitingonthisdevice = このデバイスで待機中

macos.desktopstatuspane.waitingtosync = 同期待ち

macos.desktopstatuspane.whatiswaiting = 待機中のもの

macos.desktopstatuspane.yourjournalcouldnttakeallofthis = ジャーナルが受け取れなかった部分があります。

macos.diagnostics.backlog = pending={ $count } · oldest_pending_folder_age_s={ $age } · preserved_failure_folders={ $preserved } (受け渡し状況は不明)

macos.diagnostics.unavailable = 利用できません

macos.folders.accessoff = solstoneアプリの{ $folder }へのアクセスがオフです。

macos.folders.addfolder = フォルダを追加

macos.folders.alreadyadded = { $folder }はすでに追加されています。

macos.folders.backfillstatus = 最近の日が先に処理され、それより前の日はそのあとに処理されます。進行状況は、ジャーナルの「状態」で確認できます。

macos.folders.bringin = { $count ->
   *[other] { $count }件を取り込む
}

macos.folders.bringinolder = 以前のファイルを取り込む

macos.folders.cantread = { $count ->
   *[other] ファイル{ $count }個を読み取れませんでした。
}

macos.folders.checkingfolder = このフォルダを確認しています…

macos.folders.chooseatleastone = 取り込む種類を1つ以上選んでください。

macos.folders.choosefolder = フォルダを選択

macos.folders.cloud.confirmbody.icloud = オンにすると、中身が入る可能性のあるファイルだけをダウンロードします。条件に合うものはジャーナルに入り、ダウンロードした各コピーはそのあとこのmacから削除されます。ファイルは変更されず、iCloudに残ります。低電力モードのとき、スリープ中、従量制課金接続または省データモードの接続のときは、ダウンロードは待機します。

macos.folders.cloud.confirmbody.storage = オンにすると、中身が入る可能性のあるファイルだけをダウンロードします。条件に合うものはジャーナルに入り、ダウンロードしたコピーは、お使いのストレージアプリがそれを削除して空き容量を増やすまで、このmacに残ります。ファイルは変更されず、クラウドストレージに残ります。低電力モードのとき、スリープ中、従量制課金接続または省データモードの接続のときは、ダウンロードは待機します。

macos.folders.cloud.confirmsize = 約{ $size }をダウンロードします。

macos.folders.cloud.confirmtitle.icloud = iCloudからダウンロードしますか？

macos.folders.cloud.confirmtitle.storage = クラウドストレージからダウンロードしますか？

macos.folders.cloud.downloading.icloud = { $count ->
   *[other] iCloudからダウンロードするファイルが{ $count }個あります。
}

macos.folders.cloud.downloading.storage = { $count ->
   *[other] クラウドストレージからダウンロードするファイルが{ $count }個あります。
}

macos.folders.cloud.heading.icloud = iCloud

macos.folders.cloud.heading.storage = クラウドストレージ

macos.folders.cloud.hold.lowpower = { $count ->
   *[other] ファイル{ $count }個がダウンロードを待っています。低電力モードがオンの間は、一時停止します。
}

macos.folders.cloud.hold.metered = { $count ->
   *[other] ファイル{ $count }個がダウンロードを待っています。従量制課金接続または省データモードの接続では、一時停止します。
}

macos.folders.cloud.hold.offline = { $count ->
   *[other] ファイル{ $count }個がダウンロードを待っています。オフラインの間は、一時停止します。
}

macos.folders.cloud.hold.sleeping = { $count ->
   *[other] ファイル{ $count }個がダウンロードを待っています。このmacがスリープしている間は、一時停止します。
}

macos.folders.cloud.offnote.icloud = iCloudだけに保存されているファイルの中身は、これをオンにするか、そのファイルをこのmacで開くまで入りません。

macos.folders.cloud.offnote.storage = クラウドストレージだけに保存されているファイルの中身は、これをオンにするか、そのファイルをこのmacで開くまで入りません。

macos.folders.cloud.onnote.icloud = 中身が入る可能性のあるファイルだけがダウンロードされます。条件に合うものはジャーナルに入り、ダウンロードした各コピーはそのあとこのmacから削除されます。

macos.folders.cloud.onnote.storage = 中身が入る可能性のあるファイルだけがダウンロードされます。条件に合うものはジャーナルに入り、ダウンロードしたコピーは、お使いのストレージアプリがそれを削除して空き容量を増やすまで、このmacに残ります。

macos.folders.cloud.previewoff.icloud = { $count ->
   *[other] ほかに{ $count }個がiCloudのみにあります（{ $size }）
}

macos.folders.cloud.previewoff.storage = { $count ->
   *[other] ほかに{ $count }個がクラウドストレージのみにあります（{ $size }）
}

macos.folders.cloud.previewon.icloud = { $count ->
   *[other] このうち{ $count }個は、先にiCloudからダウンロードされます（{ $size }）
}

macos.folders.cloud.previewon.storage = { $count ->
   *[other] このうち{ $count }個は、先にクラウドストレージからダウンロードされます（{ $size }）
}

macos.folders.cloud.toggle.icloud = iCloudからダウンロード

macos.folders.cloud.toggle.storage = クラウドストレージからダウンロード

macos.folders.cloud.waitingoff.icloud = { $count ->
   *[other] ファイル{ $count }個はiCloudのみにあるため、まだ取り込めません。
}

macos.folders.cloud.waitingoff.storage = { $count ->
   *[other] ファイル{ $count }個はクラウドストレージのみにあるため、まだ取り込めません。
}

macos.folders.estdays = { $count ->
   *[other] { $count }日
}

macos.folders.estgloss = 5分以内に続けて変更されたファイルは、1つの区間を共有します。詳細のみのファイルは思考を使いません。

macos.folders.estheading = ジャーナルでの処理の見積もり

macos.folders.estoffline = ジャーナルがオフラインの間、ジャーナルの見積もりは利用できません。このまま確定することもでき、その場合ファイルはこのmacで待機します。

macos.folders.estsegments = { $count ->
   *[other] 区間約{ $count }個
}

macos.folders.estthoughts = { $count ->
   *[other] 思考約{ $count }回
}

macos.folders.estunpaired = 見積もりを見るには、ジャーナルを接続してください。このまま確定することもでき、その場合ファイルはこのmacで待機します。

macos.folders.estvalues = { $segments } · { $days } · { $thoughts }

macos.folders.facetheading = 分野（任意）

macos.folders.facethelpactive = このフォルダの新しい区間は{ $facet }に入ります。

macos.folders.facethelpnone = 分野を選ぶと、このフォルダの区間にその分野が追加されます。

macos.folders.facethelpsetup = このフォルダのすべての区間は{ $facet }に入ります。

macos.folders.facetjournalupdate = 分野を選ぶには、ジャーナルをアップデートしてください。

macos.folders.facetnone = なし

macos.folders.facetoffline = ジャーナルがオフラインの間、分野は利用できません。

macos.folders.facetunpaired = 分野を選ぶには、ジャーナルを接続してください。

macos.folders.fallback = { $count ->
   *[other] ファイル{ $count }個の内容を追加できなかったため、詳細だけが入りました。
}

macos.folders.finishsetup = { $folder }のセットアップを完了してください。

macos.folders.icloudnote = iCloudまたは別のクラウドストレージアプリだけに保存されているファイルは、そのフォルダのクラウドからのダウンロードをオンにするか、このmacで開かない限り、そこに残ります。

macos.folders.intro = オンの間、solstoneアプリは選んだフォルダの変更を受け取り、5分間の区間にしてジャーナルに追加します。

macos.folders.journalupdate = ジャーナルのアップデートを待っています。変更はこのmacで待機します。

macos.folders.kind.documents = 書類

macos.folders.kind.documents.desc = PDFと長めのテキストの書類。1時間保存がないと、改訂した内容が入ります。

macos.folders.kind.notes = メモ

macos.folders.kind.notes.desc = Markdownとテキストのメモ。編集すると、変更が入ります。

macos.folders.kind.other = ほかのファイル（名前と詳細のみ）

macos.folders.kind.other.desc = インストーラー、音声、動画、そのほかのファイル。名前、サイズ、ファイルの詳細だけが入り、ファイルの中身が入ることはありません。

macos.folders.kind.photos = 写真

macos.folders.kind.photos.desc = 写真とそのほかの画像。

macos.folders.kind.screenshots = スクリーンショット

macos.folders.kind.screenshots.desc = このフォルダに保存されたスクリーンショット。

macos.folders.kind.transcripts = 文字起こし

macos.folders.kind.transcripts.desc = 字幕と保存済みの文字起こし。

macos.folders.kindsgoingforward = これらの種類の変更は、今後の分から適用されます。すでにジャーナルにあるものは残ります。

macos.folders.label = フォルダ

macos.folders.many = { $count ->
   *[other] フォルダ{ $count }個
}

macos.folders.missing = { $folder }は、もうこのmacにありません。

macos.folders.needattentionmany = { $count ->
   *[other] フォルダ{ $count }個の確認が必要です
}

macos.folders.norepeat = すでにジャーナルにある項目が、もう一度取り込まれることはありません。

macos.folders.nothinguntilconfirm = 確定するまで、このフォルダからは何も入りません。

macos.folders.off = このフォルダはオフです。すでにジャーナルにあるものは残ります。

macos.folders.oncount = { $count ->
   *[other] { $count }個オン
}

macos.folders.oneintro = オンの間、solstoneアプリは{ $folder }の変更を受け取り、5分間の区間にしてジャーナルに追加します。

macos.folders.openfolder = { $folder }を開く

macos.folders.otheroff = 選んだ種類だけがジャーナルに入ります。そのファイルが大きすぎるか読み取れない場合は、名前と詳細だけが入ります。

macos.folders.otheron = 選んだ種類以外のファイルは、種類を判別できないものも含めて、名前と詳細だけがジャーナルに入ります。選んだ種類のファイルでも、大きすぎるか読み取れない場合は、名前と詳細として入ります。

macos.folders.overlapbody = 両方の場所にあるファイルは、ジャーナルに2回入る可能性があります。別のフォルダを選ぶことも、このままこのフォルダを使うこともできます。

macos.folders.overlapchoose = 別のフォルダを選択

macos.folders.overlapfact.folder = { $name }フォルダと重なっています。

macos.folders.overlapfact.obsidian = Obsidianの保管庫（Vault）「{ $name }」と重なっています。

macos.folders.overlapfact.screenshots = スクリーンショットのフォルダ（{ $name }）と重なっています。

macos.folders.overlapheading.folder = このフォルダは{ $name }フォルダと重なっています。

macos.folders.overlapheading.obsidian = このフォルダはObsidianの保管庫（Vault）「{ $name }」と重なっています。

macos.folders.overlapheading.screenshots = このフォルダはスクリーンショットのフォルダ（{ $name }）と重なっています。

macos.folders.overlapoverride = このままこのフォルダを使う

macos.folders.pageprogresscount = { $count ->
   *[other] { $count }件中{ $done }件がジャーナルにあります
}

macos.folders.pausedcount = { $count ->
   *[other] { $count }個一時停止中
}

macos.folders.pausedfolder = このフォルダの同期を一時停止しました。再開するまで、変更はこのmacで待機します。

macos.folders.pausedmac = 変更はこのmacで待機します。

macos.folders.photos.chooseinjournal = 取り込む内容を選択

macos.folders.photos.chooseolderinjournal = ジャーナルで以前の写真を選択

macos.folders.photos.exportgeneric = 写真のエクスポートのようです。詳しくは、ジャーナルを開いてください。

macos.folders.photos.exporttakeout = Google Takeoutのエクスポートのようです。詳しくは、ジャーナルを開いてください。

macos.folders.photos.futureonlynote = 今後追加される新しい写真に適用されます。以前の写真は、スキャンしてジャーナルで選ばない限り、そのままです。

macos.folders.photos.heading = このフォルダの写真

macos.folders.photos.interpretation = フォルダの種類

macos.folders.photos.interpretationnote = 個人の写真コレクションでは、このフォルダにある日付のある写真の中からジャーナルが選べます。混在フォルダでは、日付があって、プラスの評価、キャプション、キーワードのいずれかが付いている写真か、ジャーナルで含めた写真でない限り、写真は含めません。

macos.folders.photos.keeporiginals = 元の写真ファイルを残す

macos.folders.photos.keeporiginalsnote = デフォルトでは、選んだ写真の小さなコピーが入ります。オンにすると、今後新しく選んだ写真について、元のファイル（対応している形式で最大64 MB）を残します。すでにジャーナルにある写真はそのままです。

macos.folders.photos.mixed = 混在フォルダ

macos.folders.photos.openjournal = ジャーナルで開く

macos.folders.photos.personal = 個人の写真コレクション

macos.folders.photos.scanolder = 以前の写真をスキャン

macos.folders.photos.setupintro = solstoneアプリは、ここに何があるかをジャーナルが数えられるように、まず写真の詳細をスキャンします。どこまでさかのぼるかをジャーナルで選ぶまで、写真は入りません。

macos.folders.photos.statuschoose = スキャンが完了しました。ジャーナルを開いて枚数を確認し、取り込む内容を選んでください。

macos.folders.photos.statuscounts = { $selected ->
   *[other] 選んだ写真{ $selectedDisplay }枚中{ $inJournal }枚がジャーナルにあります
}

macos.folders.photos.statusinjournal = { $count ->
   *[other] 写真{ $display }枚がジャーナルにあります
}

macos.folders.photos.statusnone = 選んだ写真はまだありません。

macos.folders.photos.statusolderscanned = 以前の写真のスキャンが完了しました。ジャーナルを開いて枚数を確認し、どこまでさかのぼるかを選んでください。

macos.folders.photos.statusoriginals = { $count ->
   *[other] 元のファイル{ $display }個を選択済み
}

macos.folders.photos.statuspaused = 写真の選択は一時停止中です。現在は写真は入りません。

macos.folders.photos.statusscanning = 写真の詳細をスキャンしています… スキャン中は、写真は入りません。

macos.folders.photos.statusscanpaused = 写真のスキャンは一時停止中です。詳細のスキャンを完了するには、solstoneアプリを開いたままにしてください。

macos.folders.photos.statusunavailable = { $count ->
   *[other] 写真{ $display }枚は利用できません
}

macos.folders.photos.statusundated = { $count ->
   *[other] 撮影日のない写真が{ $display }枚あります。ジャーナルで確認してください。
}

macos.folders.photos.statuswaiting = { $count ->
   *[other] 写真{ $display }枚がこのmacで待機中
}

macos.folders.photos.statuswaitingnew = 新しい写真を待っています。

macos.folders.photos.useselection = ジャーナルを使って写真を選ぶ

macos.folders.photos.useselectionoff = 既存の写真はそのままです。オンにすると、今後追加される新しい写真にだけ適用されます。

macos.folders.photos.useselectionon = solstoneアプリは、ファイル全体を読み取る前に写真の詳細を読み取り、どの写真を取り込むかをジャーナルが選べるようにします。

macos.folders.preview = プレビュー

macos.folders.previewboth = { $content } · { $meta }

macos.folders.previewcontentonly = { $count ->
   *[other] 内容ありのファイル{ $count }個（{ $size }）
}

macos.folders.previewcount = { $count ->
   *[other] { $count }件
}

macos.folders.previewfailed = このフォルダを読み取れず、中身を数えられませんでした。

macos.folders.previewmetaonly = { $count ->
   *[other] ほかのファイル{ $count }個（詳細のみ）
}

macos.folders.previewspan = { $count ->
   *[other] { $count }件 · { $start }～{ $end }
}

macos.folders.previewzero = 選択した既存の項目は0件

macos.folders.refused = solstoneアプリはこのフォルダを開けません。別のフォルダを選択してください。

macos.folders.refusedstorage = そのストレージアプリは、solstoneアプリがこのフォルダを開くことを許可していません。このmac上のフォルダを選んでください。

macos.folders.remove = フォルダを外す

macos.folders.removebody = このフォルダからは、これ以上何もジャーナルに入りません。すでにジャーナルにあるものは残り、{ $folder }の中身は何も変わりません。

macos.folders.removeheading = { $folder }をsolstoneアプリから外しますか？

macos.folders.repointfailed = そのフォルダに切り替えられませんでした。もう一度お試しください。

macos.folders.scopenote = サブフォルダも含みます。ダウンロードが終わっていないファイルは完了するまで待機し、隠しファイルはスキップされます。

macos.folders.stays = フォルダからファイルを削除しても、一時停止しても、オフにしても、すでにジャーナルにあるものは残ります。

macos.folders.tileprogresscount = { $count ->
   *[other] { $folder } · { $total }件中{ $count }件がジャーナルにあります
}

macos.folders.two = { $first }、{ $second }

macos.folders.unpaired = ジャーナルを接続するまで、変更はこのmacで待機します。

macos.folders.unreadable = { $folder }を読み取れません。

macos.folders.waitingcount = { $count ->
   *[other] { $count }件が同期待ち
}

macos.folders.waitingfoldercount = { $count ->
   *[other] { $folder } · { $count }件が同期待ち
}

macos.folders.whatcomesin = 取り込む内容

macos.journalimporthost.allfiles = すべてのファイル

macos.journalimporthost.filetypefilter = ファイルの種類

macos.journalmarkgeneric.mark = しるし

macos.journalmarkgeneric.notpresented = 未 · 提示

macos.journalmarkgeneric.unavailable = 利用できません

macos.journalmarkgeneric.yourjournal = 自分の · ジャーナル

macos.journalmarkgeneric.yourjournalmarknotreadyet = ジャーナル、しるしはまだ読み取っていません

macos.journalmarkgeneric.yourjournalnotsetupyet = ジャーナル、まだセットアップされていません

macos.journalmarkgeneric.yourjournalsmarkunavailablerightnow = ジャーナルのしるし、現在は利用できません

macos.list.andpair = { $first }と{ $last }

macos.list.orpair = { $first }または{ $last }

macos.local.accept = 確認すると、待機中の記憶がこのジャーナルに入ります。

macos.local.added = 追加: { $time }

macos.local.connect = ジャーナルを接続

macos.local.count = { $count ->
   *[other] { $count }件の記憶が待機中
}

macos.local.create = ジャーナルを作成

macos.local.createmenu = ジャーナルを作成…

macos.local.demodevices = デバイス

macos.local.demonetwork = ネットワーク

macos.local.demopair = デバイスをペアリング

macos.local.demowhere = 場所を見る

macos.local.doorcreate = ジャーナルをセットアップ

macos.local.doorhaveone = すでに持っています

macos.local.doorhaveonesub = ジャーナルのペアリングリンクを貼り付け

macos.local.existing = ジャーナルをすでに持っています

macos.local.find = ジャーナルを実行しているコンピューターか、すでにペアリング済みのデバイスで、ジャーナルのダッシュボードを開いてください。

macos.local.home = 記憶の居場所を作る

macos.local.homeconnected = ジャーナルは接続済みです

macos.local.homefilling = 記憶をジャーナルに入れています

macos.local.homeinvite = ソースはいつでもオンにできます。入ってきたものは、ジャーナルができるまで、このmacで待機します。

macos.local.homeleft = { $count ->
   *[other] まだジャーナルに届いていない記憶が{ $count }件あります
}

macos.local.homewaiting = { $count ->
   *[other] { $count }件の記憶がジャーナルを待っています
}

macos.local.homewaitingline = ジャーナルを接続すると、待機中のものがジャーナルに入ります。ここで作成するジャーナルは、このmacにあります。

macos.local.injournal = ジャーナル内

macos.local.more = スマートフォンでは、「その他」から始めてください。

macos.local.range = 先にジャーナルを接続すると、どこまでさかのぼるかを選ぶのは1回だけで済みます。

macos.local.replay = アニメーションをもう一度再生

macos.local.save = このデバイスは選択を保存できませんでした。もう一度お試しください。

macos.local.start = 記憶を始める

macos.local.steps = ネットワーク画面でデバイスまでスクロールし、「デバイスをペアリング」を選んでください。

macos.local.tile = このタイルを開くには、ジャーナルを接続してください。

macos.local.unknown = このmacで待機中のものをすべては数えられませんでした。

macos.local.waiting = 記憶は、ジャーナルを接続するまでこのデバイスで待機します。

macos.local.welcome = 今すぐ始められます。記憶は、ジャーナルを接続するまでこのデバイスで待機します。

macos.localaccess.noreason = 理由は示されていません

macos.menu.quitsolstone = solstoneを終了

macos.menu.yourjournalneedsanewlink = ジャーナルの新しいリンクが必要です →

macos.pairing.alreadypaired = このmacはすでにペアリング済みです。現在のペアリングは変わっていません。

macos.pairing.compare = 両方の絵とその色と角度、そして両方の単語を、ジャーナルのネットワーク画面にあるしるしと見比べてください。

macos.pairing.details = しるしの全体

macos.pairing.disconnectfirst = このmacはすでにペアリング済みです。新しいジャーナルとペアリングするには、先にこのmacの接続を解除してください。現在のペアリングは変わっていません。

macos.pairingcoordinator.couldntreachyourjournalatmakesureitsrunningth = { $slot0 }{ $value0 }のジャーナルに接続できませんでした。ジャーナルが実行中であることを確認して、もう一度お試しください。

macos.pairingcoordinator.couldntreachyourjournalmakesureitsrunningthen = ジャーナルに接続できませんでした。ジャーナルが実行中であることを確認して、もう一度お試しください。

macos.pairingcoordinator.localnetworkaccessisoff = solstoneアプリのローカルネットワークへのアクセスがオフになっているため、ジャーナルに接続できませんでした。システム設定 › プライバシーとセキュリティ › ローカルネットワークでsolstoneをオンにしてから、もう一度お試しください。

macos.pairingcoordinator.losttheconnectiontoyourjournalbeforeitanswere = ジャーナルが応答する前に、接続が切れました。もう一度お試しください。

macos.pairingcoordinator.pairingcouldntreachyourjournalcheckyourconnec = ペアリングでジャーナルに接続できませんでした。接続を確認して、もう一度お試しください。

macos.pairingcoordinator.pairingcouldntstartonthismactryagain = このmacでペアリングを開始できませんでした。もう一度お試しください。

macos.pairingcoordinator.pairinglinkaddresstypeisunsupported = ペアリングリンクのアドレスの種類に対応していません:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkbytecount = { $count ->
   *[other] ペアリングリンクのデータの長さが正しくありません: { $count }バイト
}

macos.pairingcoordinator.pairinglinkcontainsaninvalidcharacter = ペアリングリンクに無効な文字が含まれています:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkcontainsinvalidencodeddata = ペアリングリンクに無効なエンコードデータが含まれています

macos.pairingcoordinator.pairinglinkfingerprinttypeisunsupported = ペアリングリンクのフィンガープリントの種類に対応していません:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkismissingitscode = ペアリングリンクにコードがありません

macos.pairingcoordinator.pairinglinkmustusegosolstoneapp = ペアリングリンクはgo.solstone.appを使っている必要があります

macos.pairingcoordinator.pairinglinkmustusegosolstoneappgot = ペアリングリンクはgo.solstone.appを使っている必要があります。実際の値:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkmustusehttps = ペアリングリンクはhttpsを使っている必要があります

macos.pairingcoordinator.pairinglinkmustusehttpsgot = ペアリングリンクはhttpsを使っている必要があります。実際の値:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkpathmustbepgot = ペアリングリンクのパスは/pである必要があります。実際の値:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkrelayoriginisinvalid = ペアリングリンクのリレーのオリジンが無効です

macos.pairingcoordinator.pairinglinkversionisunsupported = ペアリングリンクのバージョンに対応していません:{ $slot0 }{ $value0 }

macos.pairingcoordinator.thislinkisforadifferentjournalgetafreshlinkfr = このリンクは別のジャーナルのものです。接続したいジャーナルから新しいリンクを取得してください。

macos.pairingcoordinator.thispairingwindowclosedorexpiredgetafreshlink = このペアリングの受付は終了したか、有効期限が切れました。ジャーナルのネットワーク画面から新しいリンクを取得して、もう一度お試しください。

macos.pairingcoordinator.yourjournaldidntacceptthispairinglinkgetafres = ジャーナルはこのペアリングリンクを受け付けませんでした。ジャーナルのネットワーク画面から新しいリンクを取得して、もう一度お試しください。

macos.photos.action.checknow = 今すぐ確認

macos.photos.action.choose = 取り込む内容を選択

macos.photos.action.openjournal = ジャーナルで写真を開く

macos.photos.action.scan = ライブラリをスキャン

macos.photos.action.turnoff = 写真をオフにする

macos.photos.action.turnon = 写真をオンにする

macos.photos.fact.keepswhatsin = すでにジャーナルにあるものは、一時停止してもオフにしても残ります。

macos.photos.fact.staysifdeleted = すでにジャーナルにある写真は、「写真」アプリから削除してもジャーナルに残ります。

macos.photos.hint.scan = 写真ライブラリの詳細をスキャンし、ジャーナルを開いて取り込む内容を選べるようにします。

macos.photos.hint.turnon = 写真へのアクセスの許可をmacosに求めます。

macos.photos.label = 写真

macos.photos.page.alreadygranted = solstoneアプリの写真へのアクセスは、すでにオンです。

macos.photos.page.checkretrying = solstoneアプリは新しい写真を確認できませんでした。次の確認のときに、もう一度試します。

macos.photos.page.off = 写真はオフです。すでにジャーナルにあるものは残ります。

macos.photos.page.progresscount = { $count ->
   *[other] 写真{ $total }枚中{ $done }枚を確認済み
}

macos.photos.page.scandone = スキャンが完了しました。どこまでさかのぼるかをジャーナルで選ぶまで、写真は入りません。

macos.photos.page.scanning.progresscount = { $count ->
   *[other] { $total }件中{ $checked }件をスキャンしています… 詳細のみで、写真はまだ取り込まれていません。
}

macos.photos.page.scanning.starting = ライブラリをスキャンしています… 詳細のみで、写真はまだ取り込まれていません。

macos.photos.page.steady.all = 最新の状態です。含めなかった件数の確認、一時停止、オフにする操作は、ジャーナルでできます。

macos.photos.page.steady.widen = 最新の状態です。期間を広げる、含めなかった件数の確認、一時停止、オフにする操作は、ジャーナルでできます。

macos.photos.page.systemlibrary = 写真ライブラリが複数ある場合は、システム写真ライブラリだけが入ります。

macos.photos.page.whatittakesin = オンの間、solstoneアプリはライブラリにある写真の詳細を読み取り、どの写真が自分の日々のものかをジャーナルが選べるようにします。そのあと、選ばれた写真だけの小さなコピーを受け取り、ジャーナルに追加します。元の写真はライブラリに残り、非表示の写真は決して読み取られず、ライブラリの中身は何も変更されません。

macos.photos.reason.albumcheck = ジャーナルは撮影した写真を判別できなかったため、写真を取りこぼさないよう同期を停止しました。solstoneのアップデートを確認してください。

macos.photos.reason.checkfailed = solstoneアプリは新しい写真を確認できませんでした。次の確認のときに、もう一度試します。すでにジャーナルにあるものは残ります。

macos.photos.reason.declined = solstoneアプリは写真を読み取れません。これをオンにするには、システム設定でsolstoneをオンにしてください。

macos.photos.reason.drive = 写真ライブラリは、接続されていないドライブにあります。ドライブが戻ると、このmacからの写真がまた入るようになります。

macos.photos.reason.journaltooold = ジャーナルのアップデートを待っています。

macos.photos.reason.offlater = システム設定で写真へのアクセスがオフになっているため、このmacから新しく入るものはありません。すでにジャーナルにあるものは残ります。

macos.photos.reason.restricted = このmacの制限により、solstoneアプリでは写真がオフになっています。

macos.photos.reason.scanfailed = solstoneアプリはライブラリのスキャンを完了できませんでした。次の確認のときに、もう一度試します。

macos.photos.reason.unavailable = solstoneアプリは写真ライブラリを開けないため、このmacから新しく入るものはありません。システム写真ライブラリが「写真」アプリで開くと、続きから再開します。

macos.photos.reason.unpaired = ライブラリをスキャンして、取り込む写真を選ぶには、先にジャーナルを接続してください。

macos.photos.tile.accessoff = 写真へのアクセスはオフです。

macos.photos.tile.albumcheck = 写真の同期を停止しました。solstoneのアップデートを確認してください。

macos.photos.tile.checkfailed = 新しい写真を確認できませんでした。もう一度試すには、開いてください。

macos.photos.tile.checkretrying = 新しい写真を確認できませんでした。もう一度試します。

macos.photos.tile.choose = スキャンが完了しました。ジャーナルを開いて、取り込む内容を選んでください。

macos.photos.tile.drive = 写真ライブラリのあるドライブを待っています。

macos.photos.tile.paused = 一時停止中です。写真は入っていません。

macos.photos.tile.progresscount = { $count ->
   *[other] { $total }枚中{ $done }枚を確認済み
}

macos.photos.tile.restricted = 写真へのアクセスは制限されています。

macos.photos.tile.scanfailed = ライブラリのスキャンを完了できませんでした。

macos.photos.tile.scanning = ライブラリをスキャンしています…

macos.photos.tile.steady = 「写真」アプリから

macos.photos.tile.unavailable = 写真ライブラリを開けません。

macos.photos.turnoff.body = ジャーナルへの写真の受け取りを停止し、スキャンしたライブラリの詳細を削除します。すでにジャーナルにある写真は残り、写真ライブラリの中身は何も変わりません。

macos.photos.turnoff.title = 写真をオフにしますか？

macos.screenshots.bringin = { $count ->
   *[other] スクリーンショットを{ $count }枚取り込む
}

macos.screenshots.cannotbring = { $count ->
   *[other] スクリーンショット{ $count }枚は取り込めないため、フォルダに残ります。
}

macos.screenshots.cannotread = { $count ->
   *[other] スクリーンショット{ $count }枚を読み取れませんでした。
}

macos.settings.activity = アクティビティ

macos.settings.activityfollowsyourexclusionsitcontinueswhile = アクティビティには、除外の設定が適用されます。保護された動画のために画面と音声が止まっている間も、アクティビティは続きます。タイトルがあっても、それを見たり読んだりしたという意味ではありません。

macos.settings.address = アドレス

macos.settings.addressesincludethesiteandpathwithout = アドレスにはサイトとパスが含まれ、クエリ文字列とフラグメントは含まれません。

macos.settings.advanced = 詳細設定

macos.settings.agentinstructions = エージェントへの指示

macos.settings.alertsareoffhistorystayshere = アラートはオフです。履歴はここに残ります。

macos.settings.alertsfornewnotes = 新しいお知らせのアラート

macos.settings.alreadyallowedreopensolstone = すでに許可しましたか？ solstoneを開き直す

macos.settings.alreadypaired = すでにペアリング済み ✓

macos.settings.alsochecksafarichromeedgeandbrave = Safari、Chrome、Edge、Braveも確認する

macos.settings.audioprocessing = 音声処理

macos.settings.bankcom = bank.com

macos.settings.boostmicrophoneinputlevelchangestakeeffect = マイクの入力レベルを上げます。変更はすぐに反映されます。

macos.settings.browseraddresses = ブラウザのアドレス

macos.settings.browseraddressesareunavailable = ブラウザのアドレスは利用できません

macos.settings.checkedonfirefox157settoenglish = 英語に設定したFirefox 157で確認しました。ブラウザのアップデートまたは別の言語によってタイトルが変わることがあり、その場合、プライベートウィンドウがジャーナルに入る可能性があります。ウェブページは、自分のタイトルの末尾を、Firefoxがプライベートウィンドウに付ける目印と同じにできます。その場合は、そのページを表示している通常のFirefoxのウィンドウもジャーナルに入りません。Safari、Chrome、Edge、Braveは、そのタイトルにプライベートモードを表示しません。下のオプションでは、別の方法で確認します。ほかのブラウザは判別の対象外のため、プライベートウィンドウがジャーナルに入ります。あるブラウザのすべてのウィンドウをジャーナルに入れないようにするには、上の除外するアプリにそのブラウザを追加してください。

macos.settings.chooseanopenapp = 開いているアプリを選択…

macos.settings.connect = 接続

macos.settings.connectajournaltoopenhistory = 履歴を開くには、ジャーナルを接続してください。

macos.settings.currentlyopenapps = 現在開いているアプリ

macos.settings.currentlyusing = 現在の使用量

macos.settings.debug = デバッグ

macos.settings.deliveredquietlytonotificationcenterturnonbannersandsoundifyouwantthemonscreen = 通知センターに音を鳴らさずに届きます。画面に表示したい場合は、バナーと音をオンにしてください。

macos.settings.details = 詳細

macos.settings.disconnect = 接続を解除

macos.settings.disconnected = 接続されていません

macos.settings.disconnectthismacfromyourjournalkeeps = このmacと{ $value }の接続を解除しますか？ ジャーナルにはすべてが残ります。いつでももう一度ペアリングできます。

macos.settings.foundyourjournalonthismac = このmacでジャーナルが見つかりました

macos.settings.gain = ゲイン

macos.settings.general = 一般

macos.settings.grantaccesstoseeopenapps = 開いているアプリを見るには、アクセスを許可してください

macos.settings.hidewindowswhosetitlecontainsthesekeywords = タイトルにこれらのキーワードが含まれるウィンドウを除外します。

macos.settings.history = 履歴

macos.settings.historyisntreadyinthisjournalyet = 履歴は、このジャーナルではまだ準備ができていません。

macos.settings.iconstates = アイコンの状態

macos.settings.ifbrowsersareallowedinsystemsettings = システム設定でこれらのブラウザがすでに許可されていて、開き直しても改善しない場合は、そのリストからsolstoneを外し、このオプションをオフにしてからオンに戻してください。
macos.settings.ifiphonemirroringisonmacosmayalsomirroralertsfromyouriphone = iPhoneミラーリングがオンの場合、macosはiphoneからのアラートもミラーリングすることがあります。

macos.settings.ifitconnectsagainitcomesback = もう一度接続されると、デフォルトの設定で戻ります。オフのままにするには、代わりにオフにしてください。

macos.settings.ifsolstoneisoninsystemsettings = システム設定でsolstoneがオンになっていて、開き直しても改善しない場合は、マイナスボタンでそのリストからsolstoneを外し、このオプションをオフにしてからオンに戻してください。

macos.settings.keepactivityonwhilepaused = 一時停止中もアクティビティをオンのままにする

macos.settings.keepconfirmedsegmentsfordebugging = デバッグ用に確認済みの区間を残す

macos.settings.keepprivatewindowsoutofyourjournal = プライベートウィンドウをジャーナルに入れない: 英語に設定されたFirefox

macos.settings.keepssolstonerunninglocallybutstopssending = solstoneはローカルで実行を続けますが、ジャーナルへの送信は停止します

macos.settings.keptonthismac = このmacに残しているもの

macos.settings.key = キー

macos.settings.leaveout = 除外

macos.settings.localaddressnameportorhttps = ローカルアドレス、name:port、またはhttps://...

macos.settings.lookingforyourjournalonthismac = このmacでジャーナルを探しています

macos.settings.macosisblockingalertshistorystayshere = macosがアラートをブロックしています。履歴はここに残ります。

macos.settings.macosisblockingtheseyoucanturn = macOSがこれらをブロックしています。いつでもオンに戻せます。

macos.settings.mb = { $used } MB

macos.settings.mb2 = { $storageusedmb } MB

macos.settings.microphonegain = マイクのゲイン

macos.settings.microphonepriority = マイクの優先順位

macos.settings.mubi = mubi

macos.settings.n1minutesegments = 1分間の区間

macos.settings.needahandreach = お困りですか？ お問い合わせください。喜んでお手伝いします。

macos.settings.noappsexcluded = 除外したアプリはありません

macos.settings.nopatternsadded = 追加したパターンはありません

macos.settings.notconfigured = 未設定

macos.settings.nothingavailablerightnow = 現在、利用できるものはありません

macos.settings.nothingmovedyourjournalwasalwayshere = 何も移動していません。ジャーナルは最初からここにありました。しるしで自分のジャーナルだとわかります。

macos.settings.notificationhistory = 通知履歴

macos.settings.notificationhistoryisntreadyinyourjournalyetupdateyourjournaltoopenithere = ジャーナルの通知履歴は、まだ準備ができていません。ここで開くには、ジャーナルをアップデートしてください。

macos.settings.notifications = 通知

macos.settings.notificationsareoffinmacossystemsettingsopensystemsettingsnotificationssolstonetoallowthem = macosのシステム設定で通知がオフになっています。許可するには、システム設定 > 通知 > solstoneを開いてください。

macos.settings.notificationsareonforthismac = このmacの通知はオンです。

macos.settings.notificationsareturnedoffforsolstone = solstoneの通知はオフになっています

macos.settings.notificationsonthismac = このmacの通知

macos.settings.nowebsitesleftout = 除外したウェブサイトはありません

macos.settings.onsolstonecanreadthesebrowserswindow = オン: solstoneがこれらのブラウザのウィンドウのタイトルを読み取れるため、プライベートウィンドウはジャーナルに入りません。

macos.settings.openinfinder = Finderで開く

macos.settings.openmacossystemsettings = macosのシステム設定を開く

macos.settings.opennotificationhistory = 通知履歴を開く

macos.settings.opennotificationsettings = 通知設定を開く

macos.settings.opensystemsettings = システム設定を開く

macos.settings.openyourjournaltoreadpastandunreadnotifications = これまでの通知と未読の通知を読むには、ジャーナルを開いてください。

macos.settings.pairajournalfirsttoreadnotificationhistory = 通知履歴を読むには、先にジャーナルをペアリングしてください。

macos.settings.paired = ペアリング済み ✓

macos.settings.pairing = ペアリング

macos.settings.pairinglink = ペアリングリンク

macos.settings.pairtoajournalonanotherdevice = 別のデバイスにあるジャーナルとペアリング

macos.settings.pairtoanotherjournal = 別のジャーナルとペアリング

macos.settings.pastekeyfromyourjournal = ジャーナルのキーを貼り付け

macos.settings.pausesync = 同期を一時停止

macos.settings.preservedsegments = 保持した区間

macos.settings.privatebrowsing = プライベートブラウジング

macos.settings.protectedvideo = 保護された動画

macos.settings.readsthewindowtitleandmatchesprivate = ウィンドウのタイトルを読み取り、英語に設定されたFirefoxのプライベートウィンドウを判別します。Safari、Chrome、Edge、Braveは、そのタイトルにプライベートモードを表示しません。下のオプションでは、別の方法で確認します。ほかのブラウザは判別の対象外のため、プライベートウィンドウがジャーナルに入ります。あるブラウザのすべてのウィンドウをジャーナルに入れないようにするには、除外するアプリにそのブラウザを追加してください。

macos.settings.recheckalldaysincludingpreviouslysynced = 以前に同期した日も含めて、すべての日をもう一度確認します

macos.settings.redditfacebooketc = reddit、facebookなど

macos.settings.removeapp = アプリを外す

macos.settings.removepattern = パターンを外す

macos.settings.resyncall = すべて再同期

macos.settings.safari = Safari

macos.settings.segmentsarekeptonthismacuntil = 区間は、ジャーナルが戻るまでこのmacに残します

macos.settings.sendtestnotification = テスト通知を送信

macos.settings.setupguidesolstoneappinstall = セットアップガイド: solstone.app/install

macos.settings.silencesbackgroundmusicwhennobodystalking = 誰も話していないときのBGMを無音にします

macos.settings.stopleavingout = 除外をやめる

macos.settings.storagefolder = 保存先フォルダ

macos.settings.storagesettings = ストレージの設定 →

macos.settings.strongerboostcanpickupmorebackground = 強く上げるほど、静かな部屋では周囲の雑音を拾いやすくなります。

macos.settings.supportsolstoneapp = support@solstone.app

macos.settings.switch = 切り替え

macos.settings.switched = 切り替えました ✓

macos.settings.sync = 同期

macos.settings.systemsettings = システム設定

macos.settings.systemsettingsnotificationssolstone = システム設定 → 通知 → solstone

macos.settings.testconnection = 接続をテスト

macos.settings.testrequestedforthismac = このmac向けのテスト通知を依頼しました。

macos.settings.theirprivatewindowsreachyourjournal = これらのブラウザのプライベートウィンドウはジャーナルに入ります。

macos.settings.thisissolstoneformacosthesolstone = これは、mac用のsolstoneアプリです。{ $ws }solstoneアプリは共有したものを受け取り、そのすべてがジャーナルに入ります。{ $ws }インストール場所: { $value }{ $ws }ファイル: { $path }{ $ws }ログ: { $cmd } show { $flag } '{ $value2 }' { $flag2 } { $span }{ $ws }ジャーナルのアドレス: { $value3 }{ $ws2 }受け取りが動いていない場合は、ホームを確認してください。{ $ws }同期していない場合は、ジャーナルを確認してください。{ $ws }ソースコード: { $url }

macos.settings.thisjournaldoesnthavehistoryyet = このジャーナルには、まだ履歴がありません。

macos.settings.thislinkisforadifferentjournal = このリンクは別のジャーナルのものです。そのジャーナルに切り替えますか？

macos.settings.thisreadsthewindowtitleandkeeps = ウィンドウのタイトルを読み取り、Firefoxのプライベートウィンドウがジャーナルに入らないようにします。新しいFirefoxのウィンドウは、確認している少しの間、ジャーナルに入りません。

macos.settings.titlepatterns = タイトルのパターン

macos.settings.tryagain = 再試行

macos.settings.turnonbanners = バナーをオンにする

macos.settings.turnonbannersandsound = バナーと音をオンにする

macos.settings.unlockthismactoopenit = 開くには、このmacのロックを解除してください。

macos.settings.unsyncedsegmentsareneverdeleted = 同期されていない区間が削除されることは決してありません。

macos.settings.updateyourjournaltoreadnotificationhistory = 通知履歴を読むには、ジャーナルをアップデートしてください。

macos.settings.use1minutesegmentsinsteadof5 = テスト用に、5分間ではなく1分間の区間を使う

macos.settings.viewstatus = 状態を見る →

macos.settings.wantsolstonesnotestoshowup = solstoneのお知らせをバナーと音で表示しますか？

macos.settings.websitesyouleaveout = 除外するウェブサイト

macos.settings.whenonsegmentsyourjournalhasconfirmed = オンにすると、ジャーナルが確認した区間は、削除される代わりにこのmacの別のフォルダに移動します。自分で削除するまで、たまっていきます。

macos.settings.where = 場所

macos.settings.windowsfromtheseappsarealwaysexcluded = これらのアプリのウィンドウは常に除外されます。

macos.settings.windowtitlesareunavailable = ウィンドウのタイトルは利用できません

macos.settings.workingwithacodingagenthandit = コーディングエージェントを使っていますか？ このコンテキストを渡してください。

macos.settings.x = { $value }x

macos.settings.youcanrevieworrevoketheseanytime = いつでも確認または取り消しができる場所:

macos.settings.yourjournalisgettingitsownapp = ジャーナルが専用のアプリになります

macos.settings.yourjournalisntreachablerightnowyourlocalalertpreferencebelowisstillsaved = 現在ジャーナルに接続できません。下のローカルのアラートの設定は、引き続き保存されています。

macos.settings.yourmemoriesaresentonlytoyour = 記憶は、設定したジャーナルだけに送信されます。ほかのものは何も、ほかのどこにも送信されません。

macos.setup.downloadfailed = ダウンロードに失敗しました。

macos.setup.downloadprogressisntavailable = ダウンロードの進行状況を確認できません。

macos.setup.localthinking = ローカルでの思考

macos.setup.n15minutes = 15分

macos.setup.n1hour = 1時間

macos.setup.n30minutes = 30分

macos.setup.notstarted = 未開始

macos.setup.of = { $totalstr }中{ $done }

macos.setup.orpairtoajournalonanother = または別のデバイスにあるジャーナルとペアリング

macos.setup.pairinglinkplaceholder = ペアリングリンクを貼り付け

macos.setup.speechrecognition = 音声認識

macos.setup.thesolstoneappisalreadyconnectedto = solstoneアプリは、すでにジャーナルに接続されています。

macos.setup.thesolstoneappisalreadyfinishinganother = solstoneアプリは、すでに別のセットアップの完了処理を行っています。

macos.setup.untiliresume = 自分で再開するまで

macos.setupdownloadpresentation.cancelled = キャンセル済み

macos.shared.sa12 = { $count ->
   *[other] ほかのデバイス{ $count }台から
}

macos.shared.sa3 = { $device } · { $state } · { $relative }

macos.shared.sa3state = { $device } · { $state }

macos.shared.sa3time = { $device } · { $relative }

macos.shared.sa4 = { $detail } · { $state } · { $relative }

macos.shared.sa4state = { $detail } · { $state }

macos.shared.sa4statetime = { $state } · { $relative }

macos.shared.sa4time = { $detail } · { $relative }

macos.shared.sa5 = ほかのデバイス

macos.solstonecaptureapp.settings = 設定…

macos.solstonelogsubsystem.anotherpartofsolstone = solstoneのほかの部分

macos.solstonelogsubsystem.thehelperthatkeepsthemrunning = 実行を維持するヘルパー

macos.solstonelogsubsystem.theprivatenetwork = プライベートネットワーク

macos.sources.statuson = オン · { $sources }

macos.sources.statuspaused = 一時停止中 · { $sources }

macos.statushealthsummary.morewaitingcount = { $count ->
   *[other] ほかに{ $count }個が待機中
}

macos.statushealthsummary.nothingislostsyncresumeswhenitsback = 失われたものはありません · ジャーナルが戻ると同期が再開します

macos.statushealthsummary.nothingisreachingyourjournalyet = まだジャーナルに何も届いていません

macos.statushealthsummary.paused = 一時停止中 ·{ $slot0 }{ $value0 }

macos.statushealthsummary.retryingthelastupload = 最後のアップロードを再試行中

macos.statushealthsummary.segmentwaiting.plural = { $count ->
   *[other] 区間{ $count }個が待機中
}

macos.statushealthsummary.segmentwaitinghere.plural = { $count ->
   *[other] 区間{ $count }個がここで待機中
}

macos.statushealthsummary.segmentwaitingherekeptonthismacuntilyourjourn.plural = { $count ->
   *[other] 区間{ $count }個がここで待機中 · ジャーナルがその日を読み取れるようになるまで、このmacに残します
}

macos.statushealthsummary.segmentwaitingherenothingislostsyncresumeswhe.plural = { $count ->
   *[other] 区間{ $count }個がここで待機中 · 失われたものはなく、ジャーナルが戻ると同期が再開します
}

macos.statushealthsummary.syncedto = { $slot0 }{ $value0 }に同期済み

macos.statushealthsummary.syncresumesonceyourjournalcanreadthatday = ジャーナルがその日を読み取れるようになると、同期が再開します

macos.statushealthsummary.syncresumeswhenthejournalconnectionisready = ジャーナルへの接続の準備ができると、同期が再開します

macos.statushealthsummary.yourjournalisfine = ジャーナルに問題はありません

macos.storage.nextsave = 次の保存まで{ $minutes }:{ $seconds }

macos.terminal.heldsegments = { $count ->
   *[other] 古い区間{ $count }個は移せず、このmacに残りました
}

macos.terminal.helperfailed = ターミナルの受け取りが停止し、自動では再開できませんでした。

macos.terminal.movefailed = 現在、solstone for tmuxを移行できません。もう一度お試しください。

macos.terminal.moveoldapp = solstone for tmuxを移行

macos.terminal.reason.differentjournal = 別のジャーナル

macos.terminal.reason.forbidden = ジャーナルが許可しませんでした

macos.terminal.reason.httpstatus = ジャーナルがエラーを返しました

macos.terminal.reason.journaltooold = ジャーナルが古すぎます

macos.terminal.reason.nooldpairing = 以前のペアリングはありませんでした

macos.terminal.reason.operationconflict = 確認が必要な競合があります

macos.terminal.reason.other = もう一度試します

macos.terminal.reason.paireddevicenotfound = 以前のペアリングが見つかりませんでした

macos.terminal.reason.protocolunsupported = ジャーナルのアップデートが必要です

macos.terminal.reason.replayforbidden = すでに使用済み

macos.terminal.reason.requestinvalid = リクエストが受け付けられませんでした

macos.terminal.reason.selfreplacement = 同じペアリング

macos.terminal.reason.targetconflict = すでに置き換え済み

macos.terminal.reason.unknown = 理由を確認できません

macos.terminal.unreadable = solstone for tmuxの移行記録を読み取れませんでした。削除せずに、サポートにお問い合わせください。

macos.terminaltakeover.journalunreachable = ジャーナルに接続できません

macos.ui.accessibility = アクセシビリティ

macos.ui.addresses = アドレス

macos.ui.addthesolstoneextension = このmacのブラウザにsolstoneの拡張機能を追加してください。共有したものはジャーナルに入ります。

macos.ui.always = 常に

macos.ui.browsers = ブラウザ

macos.ui.cantbesent.native.plural = { $count ->
   *[other] 区間{ $count }個を送信できません
}

macos.ui.checking = 確認中

macos.ui.choose = 選択

macos.ui.chooseyourobsidianvault = Obsidianの保管庫（Vault）を選択

macos.ui.claimednotverified = 自己申告、未検証

macos.ui.clear = クリア

macos.ui.configured = 設定済み

macos.ui.connecting = 接続中

macos.ui.couldntopenyour = ブラウザでジャーナルを開けませんでした。もう一度お試しください。

macos.ui.devicecontrolanddata = デバイスの制御とデータへのアクセス

macos.ui.diagnostics = 診断情報

macos.ui.discarded = 破棄済み

macos.ui.error = エラー

macos.ui.finish = 終える

macos.ui.fromanotherdevice = 別のデバイスから

macos.ui.granted = 許可済み

macos.ui.howthisworks = 仕組み

macos.ui.installed = インストール済み

macos.ui.lastupdated = 、最終更新: { $value }

macos.ui.linked = リンク済み

macos.ui.macoshasofffor = macOSで、solstoneの「{ $value }」がオフになっています。

macos.ui.moveit = 移行

macos.ui.movesolstonefortmux = solstone for tmuxを移行しますか？

macos.ui.movingsolstonefortmux = solstone for tmuxを移行中

macos.ui.newterminalhistoryfrom = 新しいターミナルの履歴はここから始まり、すでにジャーナルにあるものは残ります（{ $reason }）

macos.ui.noidentitypresented = アイデンティティは提示されていません

macos.ui.notchanged = 変更されていません

macos.ui.notesprogresscount = { $count ->
   *[other] { $count }件中{ $done }件のメモがジャーナルにあります
}

macos.ui.nothingthismachas = このmacに残していたものは、このリンク経由でそのジャーナルに送られていません。間違ったリンクを貼り付けたか、何か問題がある可能性があります。もう一度試すか、お問い合わせください。お手伝いします。

macos.ui.notonthismaccount = { $count ->
   *[other] { $count }件はまだこのmacにありません
}

macos.ui.obsidian = Obsidian

macos.ui.obsidianison = Obsidianはオン · { $vaultname }

macos.ui.obsidianison2 = Obsidianはオン

macos.ui.obsidianispausedyour = Obsidianは一時停止中です。メモはこのmacで待機します。

macos.ui.obsidianneedsattention = Obsidianの確認が必要です

macos.ui.ok = OK

macos.ui.pairthisappwith = このアプリをジャーナルとペアリング

macos.ui.partofthisvault = この保管庫（Vault）の一部を読み取れません。保管庫（Vault）の残りの部分は、引き続きジャーナルに入ります。

macos.ui.paused = 一時停止中

macos.ui.pausedoreverysource = 一時停止中、またはすべてのソースがオフ

macos.ui.problem = 問題: { $value }

macos.ui.relay = リレー

macos.ui.repair = 修復

macos.ui.repaired = 修復済み

macos.ui.screenpausedforwebsites = 除外したウェブサイトのため、画面は一時停止中

macos.ui.solstonefortmuxis = solstone for tmuxがまだこのmacにインストールされているため、今のところターミナルはオフのままです。

macos.ui.solstonefortmuxis2 = solstone for tmuxがまだ実行中です。

macos.ui.solstoneisalreadyrunning = solstoneはすでに実行中です。メニューバーで確認してください。

macos.ui.solstoneistheapp = solstoneはメニューバーにあるアプリで、ここで実行するコマンドはありません。{ $ws }開くには: open -a solstone{ $ws }ジャーナルのコマンドを使うには、journalアプリのメニューで「管理者のターミナルを開く」を選んでください。

macos.ui.somenotescouldnt = 一部のメモをジャーナルに入れられませんでした。solstoneアプリは、次に再起動したときにもう一度試します。

macos.ui.somethingansweredinsteadof = ジャーナルの代わりに別のものが応答しました

macos.ui.somethingansweredthismac = リレー経由で何かがこのmacに応答しましたが、このmacとペアリングされているジャーナルではありません。直接の接続に比べると、確実ではありません。

macos.ui.somethingansweredthismac2 = { $address }で何かがこのmacに応答しましたが、このmacとペアリングされているジャーナルではありません。現在そのアドレスを使っている別のデバイスか、アイデンティティがリセットされた場合は自分のジャーナルの可能性があります。「応答したもの」の下にあるしるしが、現在ジャーナルに表示されているしるしと一致する場合は、このmacをもう一度ペアリングしてください。

macos.ui.somethingsolstonefortmux = solstone for tmuxが残したものの一部を読み取れませんでした。

macos.ui.starting = 起動しています…

macos.ui.systemappprotectionoverride = システムとアプリの保護の上書き

macos.ui.takesinyourtmux = tmuxのセッションを受け取り、そのすべてがジャーナルに入ります。このmacにtmuxが必要です。このmacにSSHで接続したときも含めて、どのターミナルのセッションでも使えます。

macos.ui.terminal = ターミナル

macos.ui.terminalpaused = ターミナル: 一時停止中

macos.ui.terminalrunning = ターミナル: 実行中

macos.ui.terminalstoppedbyan = ターミナル: エラーで停止、再起動中

macos.ui.terminaltmuxisnt = ターミナル: tmuxがインストールされていません

macos.ui.thatfolderisnt = そのフォルダはObsidianの保管庫（Vault）ではないため、何も送信されませんでした。

macos.ui.thecheckofyour = ジャーナルのしるしの確認が完了しませんでした。しるしが一致しないという意味ではありません。

macos.ui.thejournalrunningon = これが自分のジャーナルであることを、solstoneアプリは確認できませんでした。

macos.ui.therecordofmoving = solstone for tmuxの移行記録を読み取れません: { $path }。削除せずに、サポートにお問い合わせください。

macos.ui.thesolstoneappcan = solstoneアプリはこの保管庫（Vault）を読み取れません。フォルダがまだそこにあることと、システム設定の「プライバシーとセキュリティ」にあるそのフォルダへのアクセスを確認してください。

macos.ui.thesolstoneappcouldn = solstoneアプリはそのフォルダを読み取れませんでした。システム設定の「プライバシーとセキュリティ」で、そのフォルダへのアクセスを確認してください。

macos.ui.thesolstoneapptakes = solstoneアプリは、このmacにある1つの保管庫（Vault）のメモを受け取ります。まずすべてのメモがジャーナルに入り、その後は変更されるたびに1件ずつ入ります。保管庫（Vault）はそのまま残ります。

macos.ui.thesolstoneextensionshows = solstoneの拡張機能は、そのブラウザから共有するものについて、ブラウザのツールバーに同じアイコンを表示します。

macos.ui.thesolstoneextensionworks = solstoneの拡張機能は、Chrome、Edge、Firefox、Safariで使えます。

macos.ui.thesolstonefortmux = このmacにあるsolstone for tmuxのログイン項目は、solstoneがインストールしたものではないため、何も変更されませんでした。

macos.ui.thisappisnt = このアプリはまだペアリングされていないため、ペアリングするまでジャーナルには何も入りません。

macos.ui.thisfoldersname = このフォルダの名前は使えません。名前を変更してから、もう一度お試しください。

macos.ui.thismovessolstonefor = solstone for tmuxをこのアプリに移行し、solstone for tmuxは今後動かなくなります。まだ待機中のものは、このアプリを通じてジャーナルに入り、入れられないものはこのmacに残ります。

macos.ui.thisneedsattentionplease = 確認が必要です: サポートにお問い合わせください

macos.ui.toolargecount = { $count ->
   *[other] 4 MBを超える{ $count }件は未送信
}

macos.ui.turningthisoffremoves = これをオフにしても、ジャーナルから削除されるものはありません。

macos.ui.turnoff = オフにする

macos.ui.unknownjournalseenat = { $address }で不明なジャーナルを検出しました

macos.ui.unknownjournalseenthrough = リレー経由で不明なジャーナルを検出しました

macos.ui.vaultsonthismac = このmacにある保管庫（Vault）

macos.ui.viewdetails = 詳細を表示

macos.ui.waiting = 待機中: { $answer }

macos.ui.waitingforajournal = ジャーナルのアップデートを待っています。メモはこのmacで待機します。

macos.ui.waitingtosynccount = { $count ->
   *[other] { $count }件が同期待ち
}

macos.ui.whatanswered = 応答したもの

macos.ui.yourcurrentpairingstays = 現在のペアリングは引き続き使われます。このmacに残していたものは、このリンク経由でそのジャーナルに送られていません。

macos.ui.yourjournalalreadyhas = ジャーナルには、「{ $vault }」という名前の保管庫（Vault）がすでにあります（{ $from }{ $when }）。続けると、両方のデバイスの変更がジャーナルに入ります。

macos.updatestabview.unknown = 不明

macos.upload.invalidurl = URLが無効です

macos.upload.notconfigured = 未設定

macos.uploadclient.cantreachyourjournalatthisaddresscheckthatits = このアドレスのジャーナルに接続できません。ジャーナルが実行中で、接続できることを確認してください。

macos.uploadclient.connectiontimedout = 接続がタイムアウトしました

macos.uploadclient.couldntpreparefilesforupload = アップロードするファイルを準備できませんでした

macos.uploadclient.invalidjournalresponse = ジャーナルの応答が無効です

macos.uploadclient.journalerror = ジャーナルのエラー（{ $value0 }）

macos.uploadclient.journalnotfound = ジャーナルが見つかりません

macos.uploadclient.nofilestoupload = アップロードするファイルがありません

macos.uploadclient.nointernetconnection = インターネットに接続されていません

macos.uploadclient.uploadexceedsjournallimits = アップロードがジャーナルの上限を超えています

macos.webtile.bar.more = その他のオプション

macos.webtile.bar.reload = 再読み込み

macos.webtile.busy = ジャーナルで開いているタイルが多すぎます。使っていないタイルを閉じるか、しばらくしてからお試しください。

macos.webtile.cantopen = 現在、このタイルを開けません。しばらくしてから、もう一度お試しください。

macos.webtile.closed = このタイルは閉じました。まだホームにある場合は、もう一度ホームから開いてください。

macos.webtile.menu.manage = タイルページで管理

macos.webtile.menu.reload = タイルを再読み込み

macos.webtile.offline = 現在ジャーナルに接続できません。このタイルを開くには再接続してください。

macos.desktopstatuspane.delete = 削除

macos.accessibility.deleteitem = { $name }を削除

macos.desktopshellmodel.goodlateafternoon = こんにちは

macos.folders.software.confirmaction = 取り込む

macos.folders.software.confirmbody = ソフトウェアパッケージの中にあるもののうち、選んだ種類と期間に合うものがジャーナルに入ります。数千個のファイルになることもあり、あとでこれをオフにしても、ジャーナルに残ります。

macos.folders.software.confirmtitle = ソフトウェアパッケージを取り込みますか？

macos.folders.software.heading = ソフトウェアパッケージ

macos.folders.software.leftout = 除外中のソフトウェアパッケージ

macos.folders.software.offnote = ツールキット、コードライブラリ、ビルドの生成物は、通常は自分で作ったものではないため、これをオンにしない限り除外されます。

macos.folders.software.onnote = ツールキット、コードライブラリ、ビルドの生成物も入りますが、選んだ種類と期間に合うものだけです。

macos.folders.software.showall = { $count }個をすべて表示

macos.folders.software.staysnote = すでにジャーナルにあるものは残ります。

macos.folders.software.toggle = ソフトウェアパッケージを取り込む
