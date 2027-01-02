macos.accessibility.deleteitem = xóa { $name }

macos.accessibility.downloadaction = { $name } { $action }

macos.accessibility.downloadrow = { $name }, { $detail }

macos.accessibility.privatewindowskept = cửa sổ riêng tư trong Safari, Chrome, Edge và Brave được giữ ngoài nhật ký của bạn

macos.accessibility.privatewindowsnotworking = việc kiểm tra Safari, Chrome, Edge và Brave không hoạt động nên cửa sổ riêng tư của các trình duyệt đó vẫn đi vào nhật ký của bạn

macos.accessibility.removeitem = gỡ { $name }

macos.addmore.import.browseall = duyệt tất cả trình nhập trong nhật ký của bạn

macos.addmore.import.browseall.sub = ứng dụng nhật ký, ghi chú, trò chuyện AI, blog, buổi tập và cơ thể, lịch và âm thanh

macos.addmore.import.fallback = mở nhật ký của bạn để xem trình nhập có hướng dẫn cho ứng dụng khác.

macos.addmore.import.file.sub = PDF, âm thanh, hình ảnh, ghi chú hoặc bản xuất ứng dụng

macos.addmore.import.file.title = nhập tệp từ máy mac này

macos.addmore.import.includes = gồm cả { $name }

macos.addmore.journal.fallback = quản lý email và các lượt đồng bộ khác trực tiếp trong nhật ký của bạn.

macos.addmore.journal.loading = đang tải nguồn của nhật ký…

macos.addmore.journal.notready = hoàn tất kết nối máy mac này trong mục nhật ký của bạn để thêm các lượt đồng bộ.

macos.addmore.journal.opensources = mở phần nguồn trong nhật ký của bạn

macos.addmore.journal.unpaired = email, trò chuyện AI và bản nhập từ ứng dụng khác cần có nhật ký.

macos.addmore.local.audio = âm thanh từ micrô của bạn và âm thanh máy tính

macos.addmore.local.browsers = trang bạn mở trên các trang web bạn cho phép

macos.addmore.local.claudecode = những gì bạn gõ trong Claude Code, câu trả lời trước đó và câu trả lời cuối của mỗi phiên

macos.addmore.local.codex = những gì bạn gõ trong Codex, câu trả lời trước đó và câu trả lời cuối của mỗi phiên

macos.addmore.local.folders = tài liệu, ghi chú, bản chép lời và hình ảnh trong thư mục đã chọn

macos.addmore.local.obsidian = ghi chú markdown từ vault trên máy mac này

macos.addmore.local.photos = ảnh mà nhật ký của bạn chọn từ thư viện Ảnh

macos.addmore.local.screen = nội dung trên màn hình và hoạt động

macos.addmore.local.screenshots = ảnh chụp màn hình đã lưu trên máy mac này

macos.addmore.local.terminal = các phiên tmux của bạn

macos.addmore.needsjournal = cần có nhật ký

macos.addmore.opensinjournal = mở trong nhật ký của bạn

macos.addmore.other.usedon = đang dùng trên { $devices }

macos.addmore.search.a11y = tìm nguồn, ứng dụng hoặc định dạng

macos.addmore.search.clear = xóa tìm kiếm

macos.addmore.search.empty = không có nguồn nào khớp

macos.addmore.search.emptydetail = thử tên ứng dụng hoặc định dạng khác.

macos.addmore.search.placeholder = tìm nguồn, ứng dụng hoặc định dạng

macos.addmore.section.import = nhập từ ứng dụng khác

macos.addmore.section.journal = kết nối với nhật ký của bạn

macos.addmore.section.otherdevices = có sẵn trên thiết bị khác của bạn

macos.addmore.section.thismac = trên máy mac này

macos.addmore.setup = thiết lập

macos.appplacementrepair.installandreopen = cài và mở lại

macos.appplacementrepair.installsolstoneinapplications = cài solstone vào thư mục Ứng dụng

macos.appplacementrepair.movesolstoneapptoapplicationsinfinderthenopen = chuyển solstone.app vào thư mục Ứng dụng trong Finder, rồi mở từ đó.

macos.appplacementrepair.openapplications = mở thư mục Ứng dụng

macos.appplacementrepair.solstonecouldntmoveitself = solstone không tự chuyển đi được

macos.appplacementrepair.solstoneisrunningfromalocationitmightnotfinda = solstone đang chạy từ một vị trí có thể không tìm lại được ở lần mở sau, nên macOS có thể không nhớ quyền ghi màn hình. hãy cài solstone vào thư mục Ứng dụng, một nơi ổn định, rồi ứng dụng sẽ tự mở lại.

macos.audio.recovered = { $count ->
   *[other] { $names } bị gián đoạn trước đó và đã quay lại. một phần đoạn này có thể bị thiếu.
}

macos.audio.recovering = { $count ->
   *[other] { $names } hiện chưa truyền vào được. ứng dụng solstone đang tự động thử lại.
}

macos.browser.held = đang giữ lại

macos.browser.hoursago = { $count ->
   *[other] { $count } giờ trước
}

macos.browser.leftoutspoken = { $count ->
   *[other] { $names } không được đưa vào những gì ứng dụng solstone nhận từ màn hình của bạn
}

macos.browser.yesterday = hôm qua

macos.capture.alldisplays = đã ngắt kết nối mọi màn hình

macos.capture.audiooutput = không tạo được đầu ra âm thanh

macos.capture.directory = không tạo được thư mục đoạn: { $error }

macos.capture.filter = thiếu SCContentFilter cho màn hình { $display }

macos.capture.finishedaudio = đoạn này đã ngừng nhận âm thanh.

macos.capture.newsegment = không bắt đầu được đoạn mới: { $error }

macos.capture.nodisplays = không có màn hình nào để tiếp nhận

macos.capture.notinitialized = trình quản lý tiếp nhận chưa được khởi tạo

macos.capture.resume = không tiếp tục được sau { $trigger }: { $error }

macos.capture.resumepausedeadline = khi hết thời gian tạm dừng

macos.capture.resumeprotectedvideocleared = khi video được bảo vệ đã tắt

macos.capture.resumerecovery = khi khôi phục

macos.capture.resumeunlock = khi mở khóa

macos.capture.resumeuser = yêu cầu của bạn

macos.capture.resumewake = khi máy thức dậy

macos.capture.rotationtimeout = chuyển đoạn hết thời gian chờ

macos.capture.screenshot = không tạo được trình chụp màn hình cho màn hình { $display }

macos.connection.samemac = đã kết nối tới nhật ký của bạn trên máy mac này

macos.connection.throughjournal = đồng bộ có thể kết nối qua nhật ký của bạn

macos.copy.accessibilitycaution = không sao chép được thông tin chẩn đoán

macos.copy.accessibilityexplanation = micrô

macos.copy.addto = thêm vào { $browser }

macos.copy.audiosourcemicrophone = một micrô

macos.copy.browsers = trình duyệt · { $brands }

macos.copy.connectednowlastpage = hiện đã kết nối · trang gần nhất { $relative }

macos.copy.connectedto = đã kết nối với { $mark }

macos.copy.couldntopenthestorepagein = không mở được trang cửa hàng trong { $browser }.

macos.copy.couldntrepair = không sửa được: { $reason }

macos.copy.createjournalonthismac = tạo nhật ký mới trên máy mac này

macos.copy.descriptionparagraph1 = sao chép thông tin chẩn đoán

macos.copy.diagnosticsbrowsersetuplabel = thiết lập trình duyệt

macos.copy.diagnosticsbrowsersseenlabel = trình duyệt đã thấy

macos.copy.error = lỗi: { $message } →

macos.copy.errorinvalidaddress = nhập địa chỉ trang web, ví dụ bank.com.

macos.copy.errorlimitreached = bạn có thể bỏ qua tối đa 200 trang web.

macos.copy.errorloginitem = máy mac không thay đổi được "khởi động cùng máy". dùng công tắc để thử lại.

macos.copy.errorsaveconfig = không lưu được thay đổi đó. thử lại.

macos.copy.errorsavesourceretrying = không lưu được thay đổi gần nhất cho { $source }. ứng dụng solstone sẽ tự động thử lại.

macos.copy.input = đầu vào { $number }, { $label }

macos.copy.input2 = đầu vào { $number }

macos.copy.journaladdressestriedlabel = địa chỉ đã thử

macos.copy.journalappdownload = tải xuống ứng dụng journal

macos.copy.journalconnectedthroughlabel = kết nối qua

macos.copy.journalconnectedthroughrelay = máy chủ chuyển tiếp

macos.copy.journalmarkconfirmaction = xác nhận dấu nhận biết của nhật ký

macos.copy.journalmarkconfirmedline = đây là nhật ký của bạn

macos.copy.journalmarkconfirmsubtext = nhật ký của bạn cũng hiện dấu nhận biết này trong trang kết nối mạng. hai dấu cần khớp chính xác.

macos.copy.journalmarkheld = đang chờ bạn xác nhận dấu nhận biết của nhật ký

macos.copy.journalmarkheldcaption = những gì đang chờ sẽ không đi vào nhật ký cho đến khi bạn xác nhận.

macos.copy.journalmarkmismatchbody = bật micrô

macos.copy.journalmarkmismatchfreshlink = lấy liên kết mới

macos.copy.journalmarkmismatchsupport = gửi email tới support@solstone.app

macos.copy.journalmarkmismatchtitle = micrô vẫn tắt cho đến khi bạn bật. những gì bạn bật sẽ đi vào nhật ký của bạn.

macos.copy.journalmarkunverifiedbody = không lưu được tiến độ thiết lập.

macos.copy.journalmodeanothermachinelabel = thiết bị khác

macos.copy.journalmodethismaclabel = máy mac này

macos.copy.journalwindowerror = không tải được nhật ký của bạn

macos.copy.lastpage = trang gần nhất { $relative }

macos.copy.lastseen = lần cuối kết nối { $relative }

macos.copy.limitsdisclosure = đã sao chép thông tin chẩn đoán vào bảng nhớ tạm

macos.copy.linkingagaintakesapairinglinkget = để liên kết lại cần một liên kết ghép nối. lấy từ trang kết nối mạng của nhật ký rồi dán vào bên dưới.

macos.copy.menubara11yawaitingmarkconfirmation = solstone · xác nhận dấu nhận biết của nhật ký

macos.copy.menubara11yerror = solstone · lỗi

macos.copy.menubara11yjournalsetupneeded = solstone · cần thiết lập nhật ký

macos.copy.menubara11yneedsattention = solstone · cần bạn xem

macos.copy.menubara11yobservingconnected = solstone · đang bật, đã kết nối

macos.copy.menubara11yobservingsavedlocally = solstone · đang bật, đã lưu trên máy

macos.copy.menubara11yobservingsyncpaused = solstone · đang bật, đã tạm dừng đồng bộ

macos.copy.menubara11ypaused = solstone · đã tạm dừng

macos.copy.menubara11ypermissionsneeded = solstone · cần cấp quyền

macos.copy.menubara11ystarting = solstone · đang khởi động

macos.copy.menubara11ywaitingforjournal = solstone · đang chờ nhật ký

macos.copy.menubarawaitingmarkconfirmation = đang bật · xác nhận dấu nhận biết của nhật ký →

macos.copy.menubarbrowsersnoneyet = trình duyệt · chưa có

macos.copy.menubarbrowserspaused = trình duyệt · solstone đã tạm dừng

macos.copy.menubarlocalonlysetupjournal = đang bật · thiết lập nhật ký của bạn →

macos.copy.menubarnosourceopensettings = đang chờ cấp quyền · mở phần quyền →

macos.copy.menubarobservationwedgeopensettings = cần bạn xem · mở cài đặt →

macos.copy.menubarobservingconnected = đang bật, đã kết nối

macos.copy.menubarobservingofflinesavedlocally = đang bật, ngoại tuyến (đã lưu trên máy) →

macos.copy.menubarsourcesoffopensettings = tất cả nguồn đang tắt · mở phần nguồn →

macos.copy.menubarsourcesoffopensettings2 = cả hai nguồn đang tắt · mở phần nguồn →

macos.copy.menubarsyncpaused = đang bật, đã tạm dừng đồng bộ

macos.copy.microphonealwayscallmode = khi đặt thành luôn bật, tai nghe này luôn ở chế độ cuộc gọi nên mọi âm thanh qua tai nghe đều nghe như cuộc gọi điện thoại.

macos.copy.microphoneinputschanged = đầu vào của thiết bị âm thanh này đã thay đổi. chọn một đầu vào cho nhật ký của bạn.

macos.copy.microphonelayoutunavailable = không đọc được các đầu vào của thiết bị âm thanh này.

macos.copy.microphonemodehelp = tai nghe Bluetooth phát âm thanh kém hơn khi mở micrô, nên mặc định chỉ đi vào nhật ký khi một ứng dụng khác, như ứng dụng gọi điện, đang dùng.

macos.copy.microphonemodewheninuse = khi ứng dụng khác dùng

macos.copy.microphoneneedschoice = thiết bị âm thanh này có hơn hai đầu vào. chọn một đầu vào cho nhật ký của bạn.

macos.copy.microphonesemptyaccessdescription = kiểm tra quyền truy cập micrô trong mục quyền.

macos.copy.microphonesemptyconnectdescription = kết nối micrô. với tai nghe Bluetooth, kiểm tra xem đã kết nối trong Cài đặt hệ thống chưa.

macos.copy.microphonesemptyopenpermissions = mở mục quyền

macos.copy.microphonesemptyopensound = mở cài đặt âm thanh

macos.copy.microphonesemptytitle = không có micrô nào

macos.copy.microphoneslistcaption = mọi micrô đang bật đều đi vào nhật ký của bạn.

macos.copy.on = đang bật · { $host }

macos.copy.pairingdisconnectconfirm = ngắt kết nối máy mac này khỏi nhật ký của bạn? nhật ký vẫn giữ mọi thứ. bạn có thể ghép nối lại bất cứ lúc nào.

macos.copy.pairingjournalupdate = máy mac này vẫn còn được ghép nối. cập nhật nhật ký trên máy tính đang chạy nhật ký. sau đó mở trang kết nối mạng trong nhật ký và kiểm tra xem mạng riêng đang bật chưa.

macos.copy.pairingsavefailed = đã ghép nối nhưng máy mac này không lưu được. thử lại.

macos.copy.permissionsopenaction = mở mục quyền →

macos.copy.profiles.native = { $value0 }{ $slot0 }·{ $slot1 }{ $value1 }{ $slot2 }hồ sơ

macos.copy.requestsendedearlycount = { $count ->
   *[other] nhật ký đã kết thúc sớm { $count } yêu cầu · lần cuối { $last }
}

macos.copy.requeststurnedawaycount = { $count ->
   *[other] nhật ký đã từ chối { $count } yêu cầu vì chạm giới hạn · lần cuối { $last }
}

macos.copy.samemachinelinkalreadylinked = đã liên kết với nhật ký của bạn trên máy mac này.

macos.copy.samemachinelinkcredentialsunavailable = máy mac này không đọc được kết nối đã lưu nên chưa liên kết được. thử lại hoặc khởi động lại solstone.

macos.copy.samemachinelinkotherjournal = máy mac này đã ghép nối với nhật ký trên thiết bị khác.

macos.copy.samemachinelinkrefused = nhật ký trên máy mac này không chấp nhận yêu cầu liên kết. thử lại, hoặc lấy liên kết ghép nối từ trang kết nối mạng của nhật ký rồi dán vào bên dưới.

macos.copy.samemachinelinkunexpected = nhật ký trên máy mac này trả về dữ liệu mà ứng dụng solstone không dùng được. thử lại, hoặc lấy liên kết ghép nối từ trang kết nối mạng của nhật ký rồi dán vào bên dưới.

macos.copy.samemachinelinkunfinished = việc liên kết không hoàn tất. thử lại.

macos.copy.samemachinelinkunreachable = không kết nối được tới nhật ký trên máy mac này. đảm bảo ứng dụng journal đang mở rồi thử lại.

macos.copy.screenintakecouldnotstart = không khởi động được một màn hình. mở cài đặt.

macos.copy.screenintakestopped = không nhận được tín hiệu từ một màn hình. mở cài đặt.

macos.copy.settingsattentionjournal = cần thiết lập nhật ký

macos.copy.settingsattentionpermissions = cần cấp quyền

macos.copy.settingsattentionprivatewindows = không kiểm tra được cửa sổ riêng tư trong Safari, Chrome, Edge và Brave

macos.copy.settingsattentionupdateavailable = có bản cập nhật

macos.copy.settingsattentionupdatecheckfailed = không kiểm tra được bản cập nhật

macos.copy.settingsdiagnosticsappversion = phiên bản ứng dụng

macos.copy.settingsdiagnosticscheckedat = kiểm tra lúc

macos.copy.settingsdiagnosticshide = ẩn thông tin chẩn đoán

macos.copy.settingsdiagnosticsingestreason = tiếp nhận vào nhật ký

macos.copy.settingsdiagnosticsingestroute = địa chỉ tiếp nhận của nhật ký

macos.copy.settingsdiagnosticsintro = tóm tắt ngắn để khắc phục sự cố.

macos.copy.settingsdiagnosticsjournallink = liên kết nhật ký

macos.copy.settingsdiagnosticslastjournalconnection = kết nối gần nhất với nhật ký

macos.copy.settingsdiagnosticsnoconnection = chưa có kết nối

macos.copy.settingsdiagnosticsnolinkrefusals = không có yêu cầu nào bị từ chối hay kết thúc sớm

macos.copy.settingsdiagnosticsnorecentcodes = chưa có mã trạng thái gần đây

macos.copy.settingsdiagnosticsrecentstatecodes = mã trạng thái gần đây

macos.copy.settingsdiagnosticsshow = hiện thông tin chẩn đoán

macos.copy.settingslastdeliverylabel = thêm vào nhật ký lần cuối

macos.copy.settingslastdeliverynever = chưa thêm gì

macos.copy.settingslocaljournalfoundexisting = đã tìm thấy một nhật ký có sẵn trên máy mac này

macos.copy.settingslocaljournalinstallexisting = cài ứng dụng journal để đưa nhật ký trực tuyến trở lại

macos.copy.settingslocaljournalopenexisting = mở ứng dụng journal để đưa nhật ký trực tuyến trở lại

macos.copy.settingslogexportaction = hiện log gần đây

macos.copy.settingslogexportempty = không có log nào trong 24 giờ qua

macos.copy.settingslogexportfailed = không đọc được log gần đây

macos.copy.settingslogexportintro = đọc tối đa 24 giờ log gần nhất từ solstone trên máy mac này. lưu một bản sao nếu bạn muốn.

macos.copy.settingslogexportpartial = không đọc được một số log

macos.copy.settingslogexportpreviewsubset = đang hiện %d mục mới nhất trong %d mục. lưu sẽ ghi tất cả.

macos.copy.settingslogexportworking = đang đọc log gần đây…

macos.copy.settingslogexportwritefailed = không lưu được bản sao

macos.copy.settingsnextcheckstatus = tiếp theo: kiểm tra trạng thái →

macos.copy.settingsnextconnectjournal = tiếp theo: kết nối nhật ký của bạn →

macos.copy.settingsnextgrantpermissions = tiếp theo: cấp quyền →

macos.copy.settingsobservationattention = cần bạn xem

macos.copy.settingsobservationerror = có phần đang gặp lỗi

macos.copy.settingsobservationnojournal = đang bật · chưa có nhật ký

macos.copy.settingsobservationnotreaching = đang bật · không kết nối được tới nhật ký của bạn

macos.copy.settingsobservationobserving = đang bật · kết nối được tới nhật ký của bạn

macos.copy.settingsobservationprotectedvideo = đã tạm dừng vì video được bảo vệ

macos.copy.settingsobservationsavedlocally = đang bật · đã lưu trên máy mac này, hiện chưa kết nối tới nhật ký của bạn

macos.copy.settingspermissionscheckstatus = kiểm tra trạng thái →

macos.copy.settingspermissionsenablemicrophone = bật micrô

macos.copy.settingspermissionsenablescreenrecording = bật ghi màn hình →

macos.copy.settingspermissionslivenotrunning = đã cấp quyền, hiện chưa bật

macos.copy.settingspermissionsliveoffhint = đã tắt trong mục nguồn.

macos.copy.settingspermissionsliveonhint = bạn có thể tạm dừng mọi thứ bất cứ lúc nào.

macos.copy.settingspermissionslivepausedactivityhint = khi ứng dụng tạm dừng, chỉ hoạt động trên màn hình đi vào nhật ký của bạn.

macos.copy.settingspermissionslivepausedhint = không có gì mới từ ứng dụng này đi vào nhật ký của bạn khi đang tạm dừng.

macos.copy.settingspermissionsmicdenied = quyền truy cập micrô đang tắt. nếu bạn đã bỏ lỡ hoặc từ chối hộp thoại, hãy bật solstone trong Cài đặt hệ thống.

macos.copy.settingspermissionsmicrestricted = quyền truy cập micrô bị máy mac này giới hạn.

macos.copy.settingspermissionsmicrophonebreadcrumb = Cài đặt hệ thống › Quyền riêng tư & Bảo mật › Micrô

macos.copy.settingspermissionsopensystemsettings = mở Cài đặt hệ thống →

macos.copy.settingspermissionsscreenexplainer = cấp quyền để những gì bạn chia sẻ đi vào nhật ký của bạn.

macos.copy.settingspermissionsscreenrecordingbreadcrumb = Cài đặt hệ thống › Quyền riêng tư & Bảo mật › Bản ghi âm thanh hệ thống & màn hình

macos.copy.settingspermissionsscreenrecordingresethint = nếu solstone đã có trong thư mục Ứng dụng nhưng không hiện trong Bản ghi âm thanh hệ thống & màn hình, hãy gỡ mục solstone cũ rồi thử bật lại quyền ghi màn hình.

macos.copy.settingspermissionsscreenreopen = đã bật rồi? mở lại solstone

macos.copy.settingspermissionsscreenwaiting = đang chờ bạn bật solstone trong Cài đặt hệ thống…

macos.copy.settingsprereqpermissions = bạn cũng cần cấp quyền →

macos.copy.settingssetupgrouptitle = kiểm tra thiết lập

macos.copy.settingssetupjournalappaction = mở cài đặt nhật ký →

macos.copy.settingssetupjournalapplabel = ứng dụng journal

macos.copy.settingssetupjournalappneedsattention = chưa cài

macos.copy.settingssetupjournallinkaction = kết nối nhật ký của bạn →

macos.copy.settingssetupjournallinkneedsattention = chưa liên kết

macos.copy.settingssetupscreenrecordingaction = cấp quyền →

macos.copy.settingssetupscreenrecordinglabel = ghi màn hình

macos.copy.settingssetupsharedcouldnotcheck = không kiểm tra được

macos.copy.settingssetupsharednotgranted = chưa cấp quyền

macos.copy.settingssetupsharednotrequired = không cần trên máy mac này

macos.copy.settingssetupsolappaction = mở thư mục Ứng dụng →

macos.copy.settingssetupsolapplabel = ứng dụng solstone

macos.copy.settingssetupsolappneedsattention = cần di chuyển

macos.copy.settingssetupsolappready = trong thư mục Ứng dụng

macos.copy.settingssetupverdictready = thiết lập đã sẵn sàng

macos.copy.settingssetupverdictunavailable = một số bước kiểm tra thiết lập không có sẵn

macos.copy.settingstryagaininflight = đang thử lại…

macos.copy.setupacknowledgementfailed = nhật ký của bạn chưa nhận được phản hồi. thử lại.

macos.copy.setupconnectedexplanation = ứng dụng solstone trên máy mac này và nhật ký của bạn đã kết nối. những gì bạn bật sẽ đi vào nhật ký của bạn.

macos.copy.setupconnectjournalchoice = kết nối với nhật ký bạn đã có

macos.copy.setupconnecttoyourjournal = kết nối với nhật ký của bạn

macos.copy.setupcouldntfinish = chưa thiết lập xong. thử lại.

macos.copy.setupcouldntinstalljournalapp = không cài được ứng dụng journal vào thư mục Ứng dụng. tải xuống, kéo vào thư mục Ứng dụng rồi nhập tên và mật khẩu quản trị viên khi máy mac hỏi. sau đó thử lại.

macos.copy.setupcouldntreachyourjournal = không kết nối được tới nhật ký của bạn. thử lại.

macos.copy.setupcouldntverifymark = không xác minh được dấu nhận biết của nhật ký. thử lại.

macos.copy.setupcreatejournalchoice = tạo nhật ký của bạn trên máy mac này

macos.copy.setupjournalcardbody = mọi thứ ứng dụng solstone nhận đều đi vào nhật ký của bạn. nhật ký của bạn nằm trên máy tính bạn chọn.

macos.copy.setupjournalstillbeingsetup = nhật ký của bạn vẫn đang được thiết lập.

macos.copy.setupmicrophonestatusoff = micrô đang tắt

macos.copy.setupmicrophonestatuson = micrô đang bật

macos.copy.setupmicrophonestatuspaused = micrô đã tạm dừng

macos.copy.setupopeningyourjournal = đang mở nhật ký của bạn…

macos.copy.setupopenthejournalapptocontinue = mở ứng dụng journal để tiếp tục.

macos.copy.setupscreenandcomputersound = màn hình và âm thanh máy tính

macos.copy.setupscreenexplainer = màn hình đi vào nhật ký của bạn, kèm ứng dụng bạn dùng và tiêu đề cửa sổ. mục này vẫn tắt cho đến khi bạn bật.

macos.copy.setupscreenheadline = chia sẻ màn hình

macos.copy.setupscreenleftout = 1Password, Bitwarden và các ứng dụng quản lý mật khẩu khác trong cài đặt được bỏ qua, nhưng trình quản lý mật khẩu trong trình duyệt thì không bị bỏ qua.

macos.copy.setupscreenshowshere = màn hình của bạn sẽ hiện ở đây khi bật.

macos.copy.setupscreenstatusoff = màn hình đang tắt

macos.copy.setupscreenstatuson = màn hình đang bật

macos.copy.setupscreenstatuspaused = màn hình đã tạm dừng

macos.copy.setupscreenstorage = những gì bạn chia sẻ ở lại trên máy mac này cho đến khi đi vào nhật ký trên thiết bị của bạn. nhật ký của bạn luôn riêng tư, chỉ là của bạn.

macos.copy.setupturnonscreen = bật nguồn màn hình

macos.copy.setupwelcomeheadline = chào mừng bạn đến với solstone.

macos.copy.shortcuterrorcmdorctrl = dùng phím Command hoặc Control với phím khác.

macos.copy.shortcuterrorconflict = phím tắt này macos đang dùng. chọn phím khác.

macos.copy.shortcuterrorunavailable = phím tắt này không dùng được. chọn phím khác.

macos.copy.shortcutmenurecovery = phím tắt không dùng được. mở cài đặt để chọn phím khác.

macos.copy.shortcutpermissionnote = không cần thêm quyền nào trên macos.

macos.copy.shortcutpress = nhấn một phím tắt

macos.copy.shortcutsectiondescription = tạm dừng hoặc tiếp tục từ mọi ứng dụng

macos.copy.shortcutsectiontitle = phím tắt

macos.copy.shortcutset = đặt phím tắt

macos.copy.sourcesbrowsercannotstart = hiện không khởi động được trang trình duyệt.

macos.copy.sourcesbrowserdeliveryfailed = đang giữ trên máy mac này, hiện chưa tới được nhật ký của bạn

macos.copy.sourcesbrowserdiscardfailed = chưa bỏ hết được. phần còn lại vẫn ở trên máy mac này.

macos.copy.sourcesbrowserdraining = trang trình duyệt đang tắt. không nhận thêm gì mới từ trình duyệt; tắt không ngăn những gì đang giữ trên máy mac này đi vào nhật ký.

macos.copy.sourcesbrowserfull = chỗ chứa trên máy mac này cho những gì bạn chia sẻ từ trình duyệt đã đầy.

macos.copy.sourcesbrowserheadlineready = đang bật · chỉ trang trình duyệt

macos.copy.sourcesbrowserheadlinewaiting = đang bật · đang chờ trình duyệt kết nối

macos.copy.sourcesbrowserintakeoff = trang trình duyệt đang tắt. không nhận thêm gì mới từ trình duyệt.

macos.copy.sourcesbrowserlostandheld = một số trang trình duyệt không giữ được nên sẽ không đi vào nhật ký của bạn. hiện không nhận thêm trang trình duyệt mới.

macos.copy.sourcesbrowserneedsappupdate = cần cập nhật ứng dụng solstone

macos.copy.sourcesbrowserneedsextupdate = cần cập nhật tiện ích mở rộng

macos.copy.sourcesbrowsernewerextension = tiện ích mở rộng solstone trong trình duyệt cần ứng dụng solstone mới hơn. xem mục cập nhật.

macos.copy.sourcesbrowserpaused = đã tạm dừng cùng phần còn lại của ứng dụng solstone, trừ khi tiện ích mở rộng solstone được đặt tiếp tục chạy. tạm dừng không ngăn những gì đã nhận đi vào nhật ký.

macos.copy.sourcesbrowserregistrationbroken = trình duyệt không tìm thấy ứng dụng solstone trên máy mac này.

macos.copy.sourcesbrowsersafarioff = đang tắt trong Safari. đánh dấu chọn solstone trong Phần mở rộng để bật.

macos.copy.sourcesbrowsersafarion = đang bật trong Safari

macos.copy.sourcesbrowsersafarisettingsaction = mở cài đặt Safari

macos.copy.sourcesbrowsersafarisettingsfailed = không mở được cài đặt Safari. trong Safari, mở cài đặt rồi chọn Phần mở rộng.

macos.copy.sourcesbrowsersafariunavailable = không kiểm tra được tiện ích mở rộng solstone trong Safari

macos.copy.sourcesbrowsersnohistory = chưa có trình duyệt nào kết nối

macos.copy.sourcesbrowserstale = một số trang trình duyệt đã chờ hơn một tuần để đi vào nhật ký của bạn. các trang đó vẫn đang ở trên máy mac này.

macos.copy.sourcesbrowserunknown = chưa rõ trạng thái trình duyệt.

macos.copy.sourcesgrantorchange = cấp quyền bên dưới hoặc bật nguồn còn lại.

macos.copy.sourceshelp = những gì bạn bật ở đây sẽ đi vào nhật ký của bạn.

macos.copy.sourcesnone = tất cả nguồn đang tắt

macos.copy.sourcesnone2 = cả hai nguồn đang tắt

macos.copy.sourcesnonegranted = những gì bạn bật chưa được cấp quyền

macos.copy.sourcesnonereason = không nhận thêm gì mới cho đến khi bạn bật lại một nguồn. tắt nguồn không ngăn những gì đang giữ trên máy mac này đi vào nhật ký.

macos.copy.sourcesnonereason2 = không có gì đi vào nhật ký của bạn cho đến khi bạn bật lại một nguồn.

macos.copy.sourcesopenaction = mở mục nguồn →

macos.copy.sourcesrestart = khởi động lại ngay

macos.copy.sourcesrestartready = đã cấp quyền. solstone cần khởi động lại trước khi nội dung trên màn hình đi vào nhật ký của bạn.

macos.copy.sourcesscreendenied = chưa cấp quyền màn hình. micrô vẫn chạy riêng được.

macos.copy.sourcessegmentsexplainer = màn hình và âm thanh bạn bật ở đây đi vào nhật ký theo từng đoạn 5 phút. cho đến khi nhật ký xác nhận đã nhận, các đoạn đó chờ trên máy mac này. mặc định, sau khi xác nhận, bản sao trên máy sẽ được gỡ.

macos.copy.sourcesunavailable = nguồn bạn bật chưa khởi động được

macos.copy.sourcesunavailablereason = thiết bị có thể đang được ứng dụng khác dùng hoặc chưa cắm.

macos.copy.stepof = bước { $n }/{ $m }

macos.copy.theappisntavailable = ứng dụng không có sẵn

macos.copy.theappsconnectioncouldntbe = không kiểm tra được kết nối của ứng dụng

macos.copy.theappsfilescouldntbe = không kiểm tra được tệp của ứng dụng

macos.copy.thebrowsersetupcouldntbechanged = không thay đổi được thiết lập trình duyệt

macos.copy.thesetupcouldntbechecked = không kiểm tra được thiết lập

macos.copy.thismacissetupfora = máy mac này được thiết lập cho nhật ký tại { $address }, nên muốn liên kết lại, bạn cần liên kết ghép nối từ nhật ký đó. lấy từ trang kết nối mạng của nhật ký rồi dán vào bên dưới.

macos.copy.tried = đã thử { $last }

macos.copy.triedand = đã thử { $value } và { $last }

macos.desktopshellmodel.activitycouldntbesavedcheckfreespaceonthismac = không lưu được hoạt động trên màn hình. kiểm tra dung lượng trống trên máy mac này.

macos.desktopshellmodel.activityisstillon = hoạt động trên màn hình vẫn đang bật.

macos.desktopshellmodel.addthesolstoneextensiontoabrowseronthismac = thêm tiện ích mở rộng solstone vào trình duyệt trên máy mac này.

macos.desktopshellmodel.ascreencouldntstart = không khởi động được một màn hình.

macos.desktopshellmodel.ascreenisntcomingthrough = không nhận được tín hiệu từ một màn hình.

macos.desktopshellmodel.audio = âm thanh

macos.desktopshellmodel.browserpagesstartonceyoupairthismacwithajourn = trang trình duyệt bắt đầu khi bạn ghép nối máy mac này với nhật ký.

macos.desktopshellmodel.checkforupdates = kiểm tra cập nhật…

macos.desktopshellmodel.chooseavaulttostart = chọn một vault để bắt đầu.

macos.desktopshellmodel.confirmmarkcount = { $count ->
   *[other] xác nhận dấu nhận biết · { $count } mục đang chờ
}

macos.desktopshellmodel.connected = đã kết nối

macos.desktopshellmodel.goodafternoon = chào buổi chiều

macos.desktopshellmodel.goodevening = chào buổi tối

macos.desktopshellmodel.goodlateafternoon = chào buổi chiều

macos.desktopshellmodel.goodmorning = chào buổi sáng

macos.desktopshellmodel.hoursago.plural = { $count ->
   *[other] { $count } giờ trước
}

macos.desktopshellmodel.items.plural = { $count ->
   *[other] { $display } mục
}

macos.desktopshellmodel.lessthanaminute = chưa đến một phút

macos.desktopshellmodel.microphoneaccessisoffforthesolstoneapp = quyền truy cập micrô đang tắt cho ứng dụng solstone.

macos.desktopshellmodel.minutes.plural = { $count ->
   *[other] { $display } phút
}

macos.desktopshellmodel.needsattention = { $value0 }{ $slot0 }cần bạn xem

macos.desktopshellmodel.notes.plural = { $count ->
   *[other] { $display } ghi chú
}

macos.desktopshellmodel.nothingyet = chưa có gì

macos.desktopshellmodel.notreachingyourjournalrightnow = hiện chưa kết nối được tới nhật ký của bạn

macos.desktopshellmodel.offlinecount = { $count ->
   *[other] ngoại tuyến · { $count } mục đang chờ
}

macos.desktopshellmodel.onthesitesyouallowthesolstoneextensiontakesin = trên các trang web bạn cho phép, tiện ích mở rộng solstone nhận văn bản và bố cục sơ bộ của trang, và tất cả đi vào nhật ký của bạn.

macos.desktopshellmodel.opensettings = mở cài đặt

macos.desktopshellmodel.pages.plural = { $count ->
   *[other] { $display } trang
}

macos.desktopshellmodel.pairagain = ghép nối lại

macos.desktopshellmodel.pairagaincount = { $count ->
   *[other] ghép nối lại · { $count } mục đang chờ
}

macos.desktopshellmodel.pausedlessthanaminuteleft = đã tạm dừng, còn chưa đến một phút

macos.desktopshellmodel.pauseduntilyouresume = đã tạm dừng cho đến khi bạn tiếp tục

macos.desktopshellmodel.photos.plural = { $count ->
   *[other] { $display } ảnh
}

macos.desktopshellmodel.readytosetup = sẵn sàng thiết lập

macos.desktopshellmodel.screenrecordingisoffforthesolstoneapp = quyền ghi màn hình đang tắt cho ứng dụng solstone.

macos.desktopshellmodel.settingup = đang thiết lập

macos.desktopshellmodel.since = { $value0 }, từ{ $slot0 }{ $value1 }

macos.desktopshellmodel.syncblocked = nhật ký của bạn hiện không nhận mục mới

macos.desktopshellmodel.syncingcount = { $count ->
   *[other] { $count } mục đang đồng bộ
}

macos.desktopshellmodel.syncinglinger = đang đồng bộ

macos.desktopshellmodel.syncpausedcount = { $count ->
   *[other] đã tạm dừng đồng bộ · { $count } mục đang chờ
}

macos.desktopshellmodel.thesolstoneappneedsmicrophoneaccess = ứng dụng solstone cần quyền truy cập micrô.

macos.desktopshellmodel.thesolstoneappneedsscreenrecordingaccess = ứng dụng solstone cần quyền ghi màn hình.

macos.desktopshellmodel.thesolstoneapptakesinyourtmuxsessionsandallof = ứng dụng solstone nhận các phiên tmux của bạn, và tất cả đi vào nhật ký của bạn. cần có tmux trên máy mac này, và hoạt động trong mọi phiên terminal, kể cả khi bạn SSH vào máy mac này.

macos.desktopshellmodel.tmuxisntinstalled = chưa cài tmux.

macos.desktopshellmodel.turnitonanytime = bật lúc nào cũng được.

macos.desktopshellmodel.updateready = có bản cập nhật sẵn sàng · cài khi bạn thoát rồi mở lại

macos.desktopshellmodel.waitingcount = { $count ->
   *[other] { $count } mục đang chờ
}

macos.desktopshellmodel.whilethisisonthesolstoneapptakesinsoundfromyo = khi mục này đang bật, ứng dụng solstone nhận âm thanh từ micrô của bạn và âm thanh máy mac phát, và tất cả đi vào nhật ký của bạn.

macos.desktopshellmodel.whilethisisonthesolstoneapptakesinwhatsonyour = khi mục này đang bật, ứng dụng solstone nhận nội dung trên màn hình cùng ứng dụng và cửa sổ bạn đang dùng, và tất cả đi vào nhật ký của bạn.

macos.desktopshellmodel.withcomputersound = kèm âm thanh máy tính

macos.desktopshellmodel.withcomputersoundandactivity = kèm âm thanh máy tính và hoạt động

macos.desktopshellmodel.yesterday = hôm qua

macos.desktopshellviews.addmore = thêm nguồn

macos.desktopshellviews.addmoresources = thêm nguồn

macos.desktopshellviews.alreadyonhome = đã có trên trang chính

macos.desktopshellviews.close = đóng

macos.desktopshellviews.home = ‹ trang chính

macos.desktopshellviews.home2 = trang chính

macos.desktopstatuspane.allcaughtup = đã xử lý xong tất cả

macos.desktopstatuspane.cantcheckwaiting = hiện không kiểm tra được những gì đang chờ trên thiết bị này

macos.desktopstatuspane.confirmthemark = xác nhận dấu nhận biết

macos.desktopstatuspane.connectajournal = kết nối nhật ký

macos.desktopstatuspane.connecting = đang kết nối…

macos.desktopstatuspane.connection = kết nối

macos.desktopstatuspane.delete = xóa

macos.desktopstatuspane.everythingisinyour = mọi thứ đã ở trong nhật ký của bạn

macos.desktopstatuspane.nothingwaitingtosync = không có gì đang chờ đồng bộ

macos.desktopstatuspane.onthisdevice = trên thiết bị này

macos.desktopstatuspane.remove = xóa{ $slot0 }{ $value0 }?

macos.desktopstatuspane.status = trạng thái

macos.desktopstatuspane.thisremovesthecopyonthisdevicesowhatyourjourn = thao tác này xóa bản sao trên thiết bị này, nên những gì nhật ký của bạn chưa nhận sẽ không đến được nhật ký.

macos.desktopstatuspane.unwrittenremovefailed = không xóa được bản sao này khỏi thiết bị này. thử lại.

macos.desktopstatuspane.waitingonthisdevice = đang chờ trên thiết bị này

macos.desktopstatuspane.waitingtosync = đang chờ đồng bộ

macos.desktopstatuspane.whatiswaiting = những gì đang chờ

macos.desktopstatuspane.yourjournalcouldnttakeallofthis = nhật ký của bạn không nhận được hết phần này.

macos.diagnostics.backlog = pending={ $count } · oldest_pending_folder_age_s={ $age } · preserved_failure_folders={ $preserved } (không rõ trạng thái gửi)

macos.diagnostics.unavailable = không có sẵn

macos.folders.accessoff = quyền truy cập { $folder } đang tắt đối với ứng dụng solstone.

macos.folders.addfolder = thêm thư mục

macos.folders.alreadyadded = { $folder } đã được thêm rồi.

macos.folders.backfillstatus = những ngày cũ hơn được xử lý sau những ngày gần đây. xem tiến độ ở mục trạng thái trong nhật ký của bạn.

macos.folders.bringin = { $count ->
   *[other] đưa { $count } mục vào
}

macos.folders.bringinolder = đưa tệp cũ hơn vào

macos.folders.cantread = { $count ->
   *[other] không đọc được { $count } tệp.
}

macos.folders.checkingfolder = đang kiểm tra thư mục này…

macos.folders.chooseatleastone = chọn ít nhất một loại để đưa vào.

macos.folders.choosefolder = chọn thư mục

macos.folders.cloud.confirmbody.icloud = bật mục này chỉ tải xuống những tệp có nội dung có thể được đưa vào. phần khớp đi vào nhật ký của bạn, và từng bản sao đã tải xuống được gỡ khỏi máy mac này sau đó. tệp của bạn vẫn giữ nguyên trên iCloud. tải xuống sẽ chờ khi bật Chế độ nguồn điện thấp, khi máy ngủ hoặc trên kết nối có giới hạn dữ liệu hoặc tiết kiệm dữ liệu.

macos.folders.cloud.confirmbody.storage = bật mục này chỉ tải xuống những tệp có nội dung có thể được đưa vào. phần khớp đi vào nhật ký của bạn, và bản sao đã tải xuống ở lại trên máy mac này cho đến khi ứng dụng lưu trữ tự giải phóng. tệp của bạn vẫn giữ nguyên trên bộ lưu trữ đám mây. tải xuống sẽ chờ khi bật Chế độ nguồn điện thấp, khi máy ngủ hoặc trên kết nối có giới hạn dữ liệu hoặc tiết kiệm dữ liệu.

macos.folders.cloud.confirmsize = cần tải xuống khoảng { $size }.

macos.folders.cloud.confirmtitle.icloud = tải xuống từ iCloud?

macos.folders.cloud.confirmtitle.storage = tải xuống từ bộ lưu trữ đám mây?

macos.folders.cloud.downloading.icloud = { $count ->
   *[other] { $count } tệp cần tải xuống từ iCloud.
}

macos.folders.cloud.downloading.storage = { $count ->
   *[other] { $count } tệp cần tải xuống từ bộ lưu trữ đám mây.
}

macos.folders.cloud.heading.icloud = iCloud

macos.folders.cloud.heading.storage = bộ lưu trữ đám mây

macos.folders.cloud.hold.lowpower = { $count ->
   *[other] { $count } tệp đang chờ tải xuống. đã tạm dừng khi Chế độ nguồn điện thấp đang bật.
}

macos.folders.cloud.hold.metered = { $count ->
   *[other] { $count } tệp đang chờ tải xuống. đã tạm dừng trên kết nối có giới hạn dữ liệu hoặc tiết kiệm dữ liệu.
}

macos.folders.cloud.hold.offline = { $count ->
   *[other] { $count } tệp đang chờ tải xuống. đã tạm dừng khi ngoại tuyến.
}

macos.folders.cloud.hold.sleeping = { $count ->
   *[other] { $count } tệp đang chờ tải xuống. đã tạm dừng khi máy mac này đang ngủ.
}

macos.folders.cloud.offnote.icloud = nội dung của tệp chỉ lưu trên iCloud chưa vào được cho đến khi bạn bật mục này hoặc mở trên máy mac này.

macos.folders.cloud.offnote.storage = nội dung của tệp chỉ lưu trên bộ lưu trữ đám mây chưa vào được cho đến khi bạn bật mục này hoặc mở trên máy mac này.

macos.folders.cloud.onnote.icloud = chỉ tải xuống những tệp có nội dung có thể được đưa vào. phần khớp đi vào nhật ký của bạn, và từng bản sao đã tải xuống được gỡ khỏi máy mac này sau đó.

macos.folders.cloud.onnote.storage = chỉ tải xuống những tệp có nội dung có thể được đưa vào. phần khớp đi vào nhật ký của bạn, và bản sao đã tải xuống ở lại trên máy mac này cho đến khi ứng dụng lưu trữ tự giải phóng.

macos.folders.cloud.previewoff.icloud = { $count ->
   *[other] thêm { $count } mục chỉ có trên iCloud ({ $size })
}

macos.folders.cloud.previewoff.storage = { $count ->
   *[other] thêm { $count } mục chỉ có trên bộ lưu trữ đám mây ({ $size })
}

macos.folders.cloud.previewon.icloud = { $count ->
   *[other] { $count } mục trong số này sẽ tải xuống từ iCloud trước ({ $size })
}

macos.folders.cloud.previewon.storage = { $count ->
   *[other] { $count } mục trong số này sẽ tải xuống từ bộ lưu trữ đám mây trước ({ $size })
}

macos.folders.cloud.toggle.icloud = tải xuống từ iCloud

macos.folders.cloud.toggle.storage = tải xuống từ bộ lưu trữ đám mây

macos.folders.cloud.waitingoff.icloud = { $count ->
   *[other] { $count } tệp chỉ có trên iCloud nên chưa vào được.
}

macos.folders.cloud.waitingoff.storage = { $count ->
   *[other] { $count } tệp chỉ có trên bộ lưu trữ đám mây nên chưa vào được.
}

macos.folders.estdays = { $count ->
   *[other] { $count } ngày
}

macos.folders.estgloss = tệp thay đổi trong vòng 5 phút dùng chung một đoạn. tệp chỉ có thông tin chi tiết không tốn lượt suy nghĩ.

macos.folders.estheading = ước tính công việc trong nhật ký của bạn

macos.folders.estoffline = không có ước tính khi nhật ký của bạn ngoại tuyến. bạn vẫn có thể xác nhận và tệp sẽ chờ trên máy mac này.

macos.folders.estsegments = { $count ->
   *[other] ~{ $count } đoạn
}

macos.folders.estthoughts = { $count ->
   *[other] ~{ $count } lượt suy nghĩ
}

macos.folders.estunpaired = kết nối nhật ký để xem ước tính. bạn vẫn có thể xác nhận và tệp sẽ chờ trên máy mac này.

macos.folders.estvalues = { $segments } · { $days } · { $thoughts }

macos.folders.facetheading = khía cạnh (không bắt buộc)

macos.folders.facethelpactive = các đoạn mới từ thư mục này xếp vào { $facet }.

macos.folders.facethelpnone = chọn khía cạnh để thêm vào các đoạn từ thư mục này.

macos.folders.facethelpsetup = mọi đoạn từ thư mục này đều xếp vào { $facet }.

macos.folders.facetjournalupdate = cập nhật nhật ký của bạn để chọn khía cạnh.

macos.folders.facetnone = không có

macos.folders.facetoffline = khía cạnh không có sẵn khi nhật ký của bạn ngoại tuyến.

macos.folders.facetunpaired = kết nối nhật ký để chọn khía cạnh.

macos.folders.fallback = { $count ->
   *[other] không thêm được nội dung của { $count } tệp nên chỉ đưa thông tin chi tiết vào.
}

macos.folders.finishsetup = hoàn tất thiết lập { $folder }.

macos.folders.icloudnote = tệp chỉ lưu trên iCloud hoặc ứng dụng lưu trữ đám mây khác sẽ ở lại đó, trừ khi bạn bật tải xuống từ đám mây cho thư mục đó hoặc mở trên máy mac này.

macos.folders.intro = khi mục này đang bật, ứng dụng solstone nhận thay đổi từ các thư mục bạn chọn và thêm vào nhật ký theo từng đoạn 5 phút.

macos.folders.journalupdate = đang chờ bản cập nhật nhật ký. thay đổi chờ trên máy mac này.

macos.folders.kind.documents = tài liệu

macos.folders.kind.documents.desc = PDF và tài liệu văn bản dài hơn. bản sửa được đưa vào sau một giờ không lưu gì.

macos.folders.kind.notes = ghi chú

macos.folders.kind.notes.desc = markdown và ghi chú văn bản. thay đổi đi vào khi bạn sửa.

macos.folders.kind.other = tệp khác (chỉ tên và chi tiết)

macos.folders.kind.other.desc = trình cài đặt, âm thanh, video và tệp khác. chỉ tên, kích thước và chi tiết tệp đi vào, không bao giờ là nội dung tệp.

macos.folders.kind.photos = ảnh

macos.folders.kind.photos.desc = ảnh và hình ảnh khác.

macos.folders.kind.screenshots = ảnh chụp màn hình

macos.folders.kind.screenshots.desc = ảnh chụp màn hình đã lưu trong thư mục này.

macos.folders.kind.transcripts = bản chép lời

macos.folders.kind.transcripts.desc = phụ đề và bản chép lời đã lưu.

macos.folders.kindsgoingforward = thay đổi cho các loại này áp dụng từ giờ trở đi. những gì đã có trong nhật ký của bạn vẫn ở lại.

macos.folders.label = thư mục

macos.folders.many = { $count ->
   *[other] { $count } thư mục
}

macos.folders.missing = { $folder } không còn trên máy mac này nữa.

macos.folders.needattentionmany = { $count ->
   *[other] { $count } thư mục cần bạn xem
}

macos.folders.norepeat = mục đã có trong nhật ký của bạn sẽ không đưa vào lại.

macos.folders.nothinguntilconfirm = chưa có gì từ thư mục này đi vào cho đến khi bạn xác nhận.

macos.folders.off = thư mục này đang tắt. những gì đã có trong nhật ký của bạn vẫn ở lại.

macos.folders.oncount = { $count ->
   *[other] { $count } đang bật
}

macos.folders.oneintro = khi mục này đang bật, ứng dụng solstone nhận thay đổi từ { $folder } và thêm vào nhật ký theo từng đoạn 5 phút.

macos.folders.openfolder = mở { $folder }

macos.folders.otheroff = chỉ các loại bạn chọn đi vào nhật ký của bạn. nếu tệp thuộc loại đó quá lớn hoặc không đọc được, chỉ tên và chi tiết đi vào.

macos.folders.otheron = với tệp ngoài các loại bạn chọn, kể cả loại tệp chưa nhận ra được, chỉ tên và chi tiết đi vào nhật ký của bạn. tệp thuộc loại bạn chọn mà quá lớn hoặc không đọc được cũng chỉ vào dưới dạng tên và chi tiết.

macos.folders.overlapbody = tệp ở cả hai nơi có thể đi vào nhật ký hai lần. bạn có thể chọn thư mục khác hoặc vẫn dùng thư mục này.

macos.folders.overlapchoose = chọn thư mục khác

macos.folders.overlapfact.folder = trùng với thư mục { $name } của bạn.

macos.folders.overlapfact.obsidian = trùng với vault Obsidian ({ $name }) của bạn.

macos.folders.overlapfact.screenshots = trùng với thư mục ảnh chụp màn hình ({ $name }) của bạn.

macos.folders.overlapheading.folder = trùng với thư mục { $name } của bạn.

macos.folders.overlapheading.obsidian = trùng với vault Obsidian ({ $name }) của bạn.

macos.folders.overlapheading.screenshots = trùng với thư mục ảnh chụp màn hình ({ $name }) của bạn.

macos.folders.overlapoverride = vẫn dùng thư mục này

macos.folders.pageprogresscount = { $count ->
   *[other] { $done } / { $count } mục trong nhật ký của bạn
}

macos.folders.pausedcount = { $count ->
   *[other] { $count } đã tạm dừng
}

macos.folders.pausedfolder = bạn đã tạm dừng đồng bộ cho thư mục này. thay đổi chờ trên máy mac này cho đến khi bạn tiếp tục.

macos.folders.pausedmac = thay đổi chờ trên máy mac này.

macos.folders.photos.chooseinjournal = chọn phần đưa vào

macos.folders.photos.chooseolderinjournal = chọn ảnh cũ hơn trong nhật ký của bạn

macos.folders.photos.exportgeneric = có vẻ là bản xuất ảnh. mở nhật ký của bạn để xem chi tiết.

macos.folders.photos.exporttakeout = có vẻ là bản xuất Google Takeout. mở nhật ký của bạn để xem chi tiết.

macos.folders.photos.futureonlynote = áp dụng cho ảnh mới thêm từ giờ trở đi. ảnh cũ hơn vẫn giữ nguyên trừ khi bạn quét để chọn trong nhật ký của bạn.

macos.folders.photos.heading = ảnh trong thư mục này

macos.folders.photos.interpretation = loại thư mục

macos.folders.photos.interpretationnote = bộ sưu tập ảnh cá nhân cho phép nhật ký của bạn chọn từ các ảnh có ngày trong thư mục này. thư mục hỗn hợp bỏ qua ảnh trừ khi ảnh có ngày và có đánh giá tích cực, chú thích hoặc từ khóa, hoặc bạn đưa vào từ nhật ký của bạn.

macos.folders.photos.keeporiginals = giữ tệp ảnh gốc

macos.folders.photos.keeporiginalsnote = mặc định, bản sao nhỏ của ảnh đã chọn được đưa vào. bật mục này sẽ giữ tệp gốc (tối đa 64 MB với định dạng được hỗ trợ) cho các ảnh mới chọn từ giờ trở đi. ảnh đã có trong nhật ký của bạn vẫn giữ nguyên.

macos.folders.photos.mixed = thư mục hỗn hợp

macos.folders.photos.openjournal = mở trong nhật ký của bạn

macos.folders.photos.personal = bộ sưu tập ảnh cá nhân

macos.folders.photos.scanolder = quét ảnh cũ hơn

macos.folders.photos.setupintro = ứng dụng solstone quét chi tiết ảnh trước để nhật ký của bạn đếm số lượng có ở đây. chưa có ảnh nào đi vào cho đến khi bạn chọn lùi lại bao xa trong nhật ký.

macos.folders.photos.statuschoose = đã quét xong. mở nhật ký của bạn để xem số lượng và chọn phần đưa vào.

macos.folders.photos.statuscounts = { $selected ->
   *[other] { $inJournal } / { $selectedDisplay } ảnh đã chọn trong nhật ký của bạn
}

macos.folders.photos.statusinjournal = { $count ->
   *[other] { $display } ảnh trong nhật ký của bạn
}

macos.folders.photos.statusnone = chưa có ảnh nào được chọn.

macos.folders.photos.statusolderscanned = đã quét ảnh cũ hơn. mở nhật ký của bạn để xem số lượng và chọn lùi lại bao xa.

macos.folders.photos.statusoriginals = { $count ->
   *[other] đã chọn { $display } tệp gốc
}

macos.folders.photos.statuspaused = đã tạm dừng chọn ảnh. chưa có ảnh nào đi vào.

macos.folders.photos.statusscanning = đang quét chi tiết ảnh… chưa có ảnh nào đi vào trong lúc quét.

macos.folders.photos.statusscanpaused = đã tạm dừng quét ảnh. giữ ứng dụng solstone mở để quét xong chi tiết.

macos.folders.photos.statusunavailable = { $count ->
   *[other] { $display } ảnh không có sẵn
}

macos.folders.photos.statusundated = { $count ->
   *[other] { $display } ảnh không có ngày chụp. xem lại trong nhật ký của bạn.
}

macos.folders.photos.statuswaiting = { $count ->
   *[other] { $display } ảnh đang chờ trên máy mac này
}

macos.folders.photos.statuswaitingnew = đang chờ ảnh mới.

macos.folders.photos.useselection = chọn ảnh cùng nhật ký của bạn

macos.folders.photos.useselectionoff = ảnh đã có vẫn giữ nguyên. bật mục này chỉ áp dụng cho ảnh mới thêm từ giờ trở đi.

macos.folders.photos.useselectionon = ứng dụng solstone đọc chi tiết ảnh để nhật ký của bạn chọn ảnh cần đưa vào trước khi ứng dụng đọc tệp đầy đủ.

macos.folders.preview = xem trước

macos.folders.previewboth = { $content } · { $meta }

macos.folders.previewcontentonly = { $count ->
   *[other] { $count } tệp có nội dung ({ $size })
}

macos.folders.previewcount = { $count ->
   *[other] { $count } mục
}

macos.folders.previewfailed = không đọc được thư mục này để đếm nội dung bên trong.

macos.folders.previewmetaonly = { $count ->
   *[other] { $count } tệp khác (chỉ chi tiết)
}

macos.folders.previewspan = { $count ->
   *[other] { $count } mục · { $start } đến { $end }
}

macos.folders.previewzero = đã chọn 0 mục hiện có

macos.folders.refused = ứng dụng solstone không mở được thư mục này. chọn thư mục khác.

macos.folders.refusedstorage = ứng dụng lưu trữ đó không cho ứng dụng solstone mở thư mục này. chọn thư mục trên máy mac này.

macos.folders.remove = gỡ thư mục

macos.folders.removebody = không có gì thêm từ thư mục này đi vào nhật ký của bạn. những gì đã có trong nhật ký vẫn ở lại, và không có gì trong { $folder } thay đổi.

macos.folders.removeheading = gỡ { $folder } khỏi ứng dụng solstone?

macos.folders.repointfailed = không chuyển được sang thư mục đó. thử lại.

macos.folders.scopenote = bao gồm cả thư mục con. tệp đang tải xuống dở sẽ chờ tải xong; tệp ẩn được bỏ qua.

macos.folders.software.confirmaction = đưa vào

macos.folders.software.confirmbody = mọi thứ bên trong sẽ đi vào nhật ký nếu khớp với loại và phạm vi bạn chọn. có thể có hàng nghìn tệp, và các tệp đó vẫn ở lại nếu bạn tắt mục này sau.

macos.folders.software.confirmtitle = đưa gói phần mềm vào?

macos.folders.software.heading = gói phần mềm

macos.folders.software.leftout = đã bỏ qua gói phần mềm

macos.folders.software.offnote = bộ công cụ, thư viện mã nguồn và kết quả bản dựng thường không phải sản phẩm của riêng bạn, nên sẽ không đưa vào trừ khi bạn bật mục này.

macos.folders.software.onnote = bộ công cụ, thư viện mã nguồn và kết quả bản dựng cũng sẽ đi vào, nhưng chỉ những gì khớp với loại và phạm vi bạn chọn.

macos.folders.software.showall = hiện tất cả { $count }

macos.folders.software.staysnote = những gì đã có trong nhật ký của bạn vẫn ở lại.

macos.folders.software.toggle = đưa gói phần mềm vào

macos.folders.stays = những gì đã có trong nhật ký của bạn vẫn ở lại nếu bạn xóa tệp khỏi thư mục, tạm dừng hoặc tắt mục này.

macos.folders.tileprogresscount = { $count ->
   *[other] { $folder } · { $count } / { $total } trong nhật ký của bạn
}

macos.folders.two = { $first }, { $second }

macos.folders.unpaired = thay đổi chờ trên máy mac này cho đến khi bạn kết nối nhật ký.

macos.folders.unreadable = không đọc được { $folder }.

macos.folders.waitingcount = { $count ->
   *[other] { $count } mục đang chờ đồng bộ
}

macos.folders.waitingfoldercount = { $count ->
   *[other] { $folder } · { $count } mục đang chờ đồng bộ
}

macos.folders.whatcomesin = những gì được đưa vào

macos.journalimporthost.allfiles = tất cả tệp

macos.journalimporthost.filetypefilter = loại tệp

macos.journalmarkgeneric.mark = dấu nhận biết

macos.journalmarkgeneric.notpresented = không · hiển thị

macos.journalmarkgeneric.unavailable = không có sẵn

macos.journalmarkgeneric.yourjournal = nhật ký · của bạn

macos.journalmarkgeneric.yourjournalmarknotreadyet = nhật ký của bạn, chưa đọc dấu nhận biết

macos.journalmarkgeneric.yourjournalnotsetupyet = nhật ký của bạn, chưa thiết lập

macos.journalmarkgeneric.yourjournalsmarkunavailablerightnow = dấu nhận biết của nhật ký, hiện không có sẵn

macos.list.andpair = { $first } và { $last }

macos.list.orpair = { $first } hoặc { $last }

macos.local.accept = khi bạn xác nhận, ký ức đang chờ sẽ đi tới nhật ký này.

macos.local.added = đã thêm { $time }

macos.local.connect = kết nối nhật ký của bạn

macos.local.count = { $count ->
   *[other] { $count } ký ức đang chờ
}

macos.local.create = tạo nhật ký của bạn

macos.local.demodevices = thiết bị

macos.local.demonetwork = kết nối mạng

macos.local.demopair = ghép nối thiết bị

macos.local.demowhere = chỉ tôi chỗ mở

macos.local.doorcreate = thiết lập nhật ký

macos.local.doorhaveone = tôi đã có rồi

macos.local.doorhaveonesub = dán liên kết ghép nối từ nhật ký của bạn

macos.local.existing = tôi đã có nhật ký

macos.local.find = mở trang tổng quan của nhật ký trên máy tính đang chạy nhật ký hoặc trên thiết bị khác đã ghép nối.

macos.local.injournal = trong nhật ký của bạn

macos.local.more = trên điện thoại, bắt đầu từ "thêm".

macos.local.range = kết nối nhật ký trước để bạn chỉ phải chọn lùi lại bao xa một lần.

macos.local.replay = phát lại hoạt ảnh

macos.local.save = thiết bị này không lưu được lựa chọn của bạn. thử lại.

macos.local.start = bắt đầu ghi nhớ

macos.local.steps = trong trang kết nối mạng, cuộn đến mục thiết bị rồi chọn "ghép nối thiết bị".

macos.local.tile = kết nối nhật ký để mở ô này.

macos.local.unknown = máy mac này không đếm được tất cả những gì đang chờ.

macos.local.waiting = ký ức của bạn chờ trên thiết bị này cho đến khi bạn kết nối nhật ký.

macos.local.welcome = bạn có thể bắt đầu ngay. ký ức của bạn chờ trên thiết bị này cho đến khi bạn kết nối nhật ký.

macos.localaccess.noreason = không nêu lý do

macos.menu.quitsolstone = thoát solstone

macos.menu.yourjournalneedsanewlink = nhật ký của bạn cần liên kết mới →

macos.pairing.alreadypaired = máy mac này đã ghép nối. ghép nối hiện tại không thay đổi.

macos.pairing.compare = so sánh cả hai hình, màu sắc, góc xoay và cả hai từ với dấu nhận biết trong trang kết nối mạng của nhật ký.

macos.pairing.details = dấu nhận biết đầy đủ

macos.pairing.disconnectfirst = máy mac này đã ghép nối. ngắt kết nối máy mac này trước để ghép nối nhật ký mới. ghép nối hiện tại không thay đổi.

macos.pairingcoordinator.couldntreachyourjournalatmakesureitsrunningth = không kết nối được tới nhật ký của bạn tại{ $slot0 }{ $value0 }. đảm bảo nhật ký đang chạy rồi thử lại.

macos.pairingcoordinator.couldntreachyourjournalmakesureitsrunningthen = không kết nối được tới nhật ký của bạn. đảm bảo nhật ký đang chạy rồi thử lại.

macos.pairingcoordinator.localnetworkaccessisoff = quyền truy cập mạng cục bộ đang tắt cho ứng dụng solstone nên ứng dụng không kết nối được tới nhật ký của bạn. bật solstone trong Cài đặt hệ thống › Quyền riêng tư & Bảo mật › Mạng cục bộ, rồi thử lại.

macos.pairingcoordinator.losttheconnectiontoyourjournalbeforeitanswere = mất kết nối tới nhật ký của bạn trước khi có phản hồi. thử lại.

macos.pairingcoordinator.pairingcouldntreachyourjournalcheckyourconnec = ghép nối không kết nối được tới nhật ký của bạn. kiểm tra kết nối rồi thử lại.

macos.pairingcoordinator.pairingcouldntstartonthismactryagain = không bắt đầu ghép nối được trên máy mac này. thử lại.

macos.pairingcoordinator.pairinglinkaddresstypeisunsupported = loại địa chỉ trong liên kết ghép nối không được hỗ trợ:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkbytecount = { $count ->
   *[other] độ dài dữ liệu liên kết ghép nối không hợp lệ: { $count } byte
}

macos.pairingcoordinator.pairinglinkcontainsaninvalidcharacter = liên kết ghép nối chứa ký tự không hợp lệ:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkcontainsinvalidencodeddata = liên kết ghép nối chứa dữ liệu mã hóa không hợp lệ

macos.pairingcoordinator.pairinglinkfingerprinttypeisunsupported = loại mã nhận diện trong liên kết ghép nối không được hỗ trợ:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkismissingitscode = liên kết ghép nối thiếu mã

macos.pairingcoordinator.pairinglinkmustusegosolstoneapp = liên kết ghép nối phải dùng go.solstone.app

macos.pairingcoordinator.pairinglinkmustusegosolstoneappgot = liên kết ghép nối phải dùng go.solstone.app, nhận được{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkmustusehttps = liên kết ghép nối phải dùng https

macos.pairingcoordinator.pairinglinkmustusehttpsgot = liên kết ghép nối phải dùng https, nhận được{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkpathmustbepgot = đường dẫn liên kết ghép nối phải là /p, nhận được{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkrelayoriginisinvalid = nguồn gốc máy chủ chuyển tiếp trong liên kết ghép nối không hợp lệ

macos.pairingcoordinator.pairinglinkversionisunsupported = phiên bản liên kết ghép nối không được hỗ trợ:{ $slot0 }{ $value0 }

macos.pairingcoordinator.thislinkisforadifferentjournalgetafreshlinkfr = liên kết này dành cho một nhật ký khác. lấy liên kết mới từ nhật ký bạn muốn.

macos.pairingcoordinator.thispairingwindowclosedorexpiredgetafreshlink = hiện không có mã ghép nối nào còn hiệu lực. lấy liên kết mới từ trang kết nối mạng của nhật ký rồi thử lại.

macos.pairingcoordinator.yourjournaldidntacceptthispairinglinkgetafres = nhật ký của bạn không chấp nhận liên kết ghép nối này. lấy liên kết mới từ trang kết nối mạng của nhật ký rồi thử lại.

macos.photos.action.checknow = kiểm tra ngay

macos.photos.action.choose = chọn phần đưa vào

macos.photos.action.openjournal = mở ảnh trong nhật ký của bạn

macos.photos.action.scan = quét thư viện của bạn

macos.photos.action.turnoff = tắt mục ảnh

macos.photos.action.turnon = bật mục ảnh

macos.photos.fact.keepswhatsin = những gì đã có trong nhật ký của bạn vẫn ở lại khi bạn tạm dừng hoặc tắt mục này.

macos.photos.fact.staysifdeleted = ảnh đã có trong nhật ký của bạn vẫn ở lại nếu bạn xóa khỏi Ảnh.

macos.photos.hint.scan = quét chi tiết thư viện ảnh để bạn mở nhật ký và chọn phần đưa vào.

macos.photos.hint.turnon = xin quyền truy cập ảnh từ macos.

macos.photos.label = ảnh

macos.photos.page.alreadygranted = quyền truy cập ảnh đã bật cho ứng dụng solstone.

macos.photos.page.checkretrying = ứng dụng solstone không kiểm tra được ảnh mới. ứng dụng sẽ thử lại vào lần kiểm tra tới.

macos.photos.page.off = mục ảnh đang tắt. những gì đã có trong nhật ký của bạn vẫn ở lại.

macos.photos.page.progresscount = { $count ->
   *[other] đã kiểm tra { $done } / { $total } ảnh
}

macos.photos.page.scandone = đã quét xong. chưa có ảnh nào đi vào cho đến khi bạn chọn lùi lại bao xa trong nhật ký.

macos.photos.page.scanning.progresscount = { $count ->
   *[other] đang quét { $checked } / { $total } mục… chỉ chi tiết, chưa đưa ảnh nào vào.
}

macos.photos.page.scanning.starting = đang quét thư viện của bạn… chỉ chi tiết, chưa đưa ảnh nào vào.

macos.photos.page.steady.all = đã đồng bộ đầy đủ. xem số lượng không đưa vào, tạm dừng hoặc tắt trong nhật ký của bạn.

macos.photos.page.steady.widen = đã đồng bộ đầy đủ. mở rộng phạm vi, xem số lượng không đưa vào, tạm dừng hoặc tắt trong nhật ký của bạn.

macos.photos.page.systemlibrary = nếu bạn có nhiều hơn một thư viện ảnh, chỉ Thư viện ảnh hệ thống được đưa vào.

macos.photos.page.whatittakesin = khi mục này đang bật, ứng dụng solstone đọc chi tiết ảnh trong thư viện để nhật ký của bạn chọn ảnh thuộc về những ngày của bạn. sau đó ứng dụng chỉ nhận bản sao nhỏ của những ảnh đó và thêm vào nhật ký. bản gốc ở lại trong thư viện, ảnh ẩn không bao giờ bị đọc, và không có gì trong thư viện thay đổi.

macos.photos.reason.albumcheck = nhật ký của bạn không xác nhận được ảnh nào do bạn chụp nên đồng bộ ảnh đã dừng để tránh bỏ sót ảnh. kiểm tra bản cập nhật solstone.

macos.photos.reason.checkfailed = ứng dụng solstone không kiểm tra được ảnh mới. ứng dụng sẽ thử lại vào lần kiểm tra tới. những gì đã có trong nhật ký của bạn vẫn ở lại.

macos.photos.reason.declined = ứng dụng solstone không đọc được ảnh của bạn. bật solstone trong Cài đặt hệ thống để bật mục này.

macos.photos.reason.drive = thư viện ảnh của bạn nằm trên ổ đĩa chưa kết nối. ảnh từ máy mac này sẽ đi vào lại khi ổ đĩa được gắn lại.

macos.photos.reason.journaltooold = đang chờ bản cập nhật nhật ký.

macos.photos.reason.offlater = quyền truy cập ảnh đang tắt trong Cài đặt hệ thống nên chưa có gì mới đi vào từ máy mac này. những gì đã có trong nhật ký của bạn vẫn ở lại.

macos.photos.reason.restricted = ảnh đang tắt cho ứng dụng solstone do một hạn chế trên máy mac này.

macos.photos.reason.scanfailed = ứng dụng solstone không quét xong thư viện của bạn. ứng dụng sẽ thử lại vào lần kiểm tra tới.

macos.photos.reason.unavailable = ứng dụng solstone không mở được thư viện ảnh của bạn nên chưa có gì mới đi vào từ máy mac này. ứng dụng sẽ tiếp tục khi Thư viện ảnh hệ thống mở được trong Ảnh.

macos.photos.reason.unpaired = kết nối nhật ký của bạn trước để quét thư viện và chọn ảnh đưa vào.

macos.photos.tile.accessoff = quyền truy cập ảnh đang tắt.

macos.photos.tile.albumcheck = đồng bộ ảnh đã dừng. kiểm tra bản cập nhật solstone.

macos.photos.tile.checkfailed = không kiểm tra được ảnh mới. mở để thử lại.

macos.photos.tile.checkretrying = không kiểm tra được ảnh mới. sẽ thử lại.

macos.photos.tile.choose = đã quét. mở nhật ký của bạn để chọn phần đưa vào.

macos.photos.tile.drive = đang chờ ổ đĩa chứa thư viện ảnh của bạn.

macos.photos.tile.paused = đã tạm dừng. chưa có ảnh nào đi vào.

macos.photos.tile.progresscount = { $count ->
   *[other] đã kiểm tra { $done } / { $total }
}

macos.photos.tile.restricted = quyền truy cập ảnh bị giới hạn.

macos.photos.tile.scanfailed = không quét xong thư viện của bạn.

macos.photos.tile.scanning = đang quét thư viện của bạn…

macos.photos.tile.steady = từ Ảnh

macos.photos.tile.unavailable = không mở được thư viện ảnh của bạn.

macos.photos.turnoff.body = thao tác này dừng mục ảnh cho nhật ký của bạn và gỡ chi tiết thư viện đã quét. ảnh đã có trong nhật ký vẫn ở lại, và không có gì trong thư viện ảnh thay đổi.

macos.photos.turnoff.title = tắt mục ảnh?

macos.screenshots.bringin = { $count ->
   *[other] đưa { $count } ảnh chụp màn hình vào
}

macos.screenshots.cannotbring = { $count ->
   *[other] không đưa { $count } ảnh chụp màn hình vào được nên vẫn để lại trong thư mục.
}

macos.screenshots.cannotread = { $count ->
   *[other] không đọc được { $count } ảnh chụp màn hình.
}

macos.settings.activity = hoạt động

macos.settings.activityfollowsyourexclusionsitcontinueswhile = hoạt động trên màn hình tuân theo danh sách bỏ qua của bạn. phần này vẫn tiếp tục khi màn hình và âm thanh tạm ngừng cho video được bảo vệ. có tiêu đề không có nghĩa là bạn đã xem hay đọc.

macos.settings.address = địa chỉ

macos.settings.addressesincludethesiteandpathwithout = địa chỉ gồm trang web và đường dẫn, không gồm chuỗi truy vấn hay phần neo.

macos.settings.advanced = nâng cao

macos.settings.agentinstructions = chỉ dẫn cho tác nhân

macos.settings.alertsareoffhistorystayshere = cảnh báo đang tắt. lịch sử vẫn ở đây.

macos.settings.alertsfornewnotes = cảnh báo khi có thông báo mới

macos.settings.alreadyallowedreopensolstone = đã cho phép rồi? mở lại solstone

macos.settings.alreadypaired = đã ghép nối ✓

macos.settings.alsochecksafarichromeedgeandbrave = kiểm tra cả Safari, Chrome, Edge và Brave

macos.settings.audioprocessing = xử lý âm thanh

macos.settings.bankcom = bank.com

macos.settings.boostmicrophoneinputlevelchangestakeeffect = tăng mức âm lượng đầu vào micrô. thay đổi có hiệu lực ngay.

macos.settings.browseraddresses = địa chỉ trình duyệt

macos.settings.browseraddressesareunavailable = địa chỉ trình duyệt không có sẵn

macos.settings.checkedonfirefox157settoenglish = đã kiểm tra trên Firefox 157 dùng tiếng Anh; bản cập nhật trình duyệt hoặc ngôn ngữ khác có thể làm đổi tiêu đề, và khi đó cửa sổ riêng tư có thể đi vào nhật ký của bạn. một trang web có thể đặt phần cuối tiêu đề giống cách Firefox đánh dấu cửa sổ riêng tư, khiến cửa sổ Firefox bình thường mở trang đó cũng không được đưa vào. Safari, Chrome, Edge và Brave không hiện chế độ riêng tư trong tiêu đề đó; tùy chọn bên dưới kiểm tra theo cách khác. không đối chiếu trình duyệt khác nên cửa sổ riêng tư của các trình duyệt đó vẫn đi vào nhật ký của bạn. để giữ mọi cửa sổ của một trình duyệt ngoài nhật ký, thêm trình duyệt đó vào danh sách ứng dụng bỏ qua ở trên.

macos.settings.chooseanopenapp = chọn ứng dụng đang mở…

macos.settings.connect = kết nối

macos.settings.connectajournaltoopenhistory = kết nối nhật ký để mở lịch sử.

macos.settings.currentlyopenapps = ứng dụng đang mở

macos.settings.currentlyusing = đang dùng

macos.settings.debug = gỡ lỗi

macos.settings.deliveredquietlytonotificationcenterturnonbannersandsoundifyouwantthemonscreen = gửi im lặng vào Trung tâm thông báo. bật biểu ngữ và âm thanh nếu bạn muốn thấy trên màn hình.

macos.settings.details = chi tiết

macos.settings.disconnect = ngắt kết nối

macos.settings.disconnected = đã ngắt kết nối

macos.settings.disconnectthismacfromyourjournalkeeps = ngắt kết nối máy mac này khỏi { $value }? nhật ký vẫn giữ mọi thứ. bạn có thể ghép nối lại bất cứ lúc nào.

macos.settings.foundyourjournalonthismac = đã tìm thấy nhật ký trên máy mac này

macos.settings.gain = độ lợi

macos.settings.general = chung

macos.settings.grantaccesstoseeopenapps = cấp quyền để xem ứng dụng đang mở

macos.settings.hidewindowswhosetitlecontainsthesekeywords = ẩn cửa sổ có tiêu đề chứa các từ khóa này.

macos.settings.history = lịch sử

macos.settings.historyisntreadyinthisjournalyet = lịch sử chưa sẵn sàng trong nhật ký này.

macos.settings.iconstates = trạng thái biểu tượng

macos.settings.ifbrowsersareallowedinsystemsettings = nếu những trình duyệt này đã được cho phép trong Cài đặt hệ thống mà mở lại vẫn không được, gỡ solstone khỏi danh sách đó rồi tắt và bật lại tùy chọn này.

macos.settings.ifiphonemirroringisonmacosmayalsomirroralertsfromyouriphone = nếu Phản chiếu iPhone đang bật, macos cũng có thể phản chiếu cảnh báo từ iphone của bạn.

macos.settings.ifitconnectsagainitcomesback = nếu thiết bị kết nối lại, thiết bị sẽ trở về cài đặt mặc định. để thiết bị luôn tắt, hãy tắt thay vì gỡ.

macos.settings.ifsolstoneisoninsystemsettings = nếu solstone đã bật trong Cài đặt hệ thống mà mở lại vẫn không được, gỡ solstone khỏi danh sách đó bằng nút dấu trừ rồi tắt và bật lại tùy chọn này.

macos.settings.keepactivityonwhilepaused = giữ hoạt động bật khi tạm dừng

macos.settings.keepconfirmedsegmentsfordebugging = giữ các đoạn đã xác nhận để gỡ lỗi

macos.settings.keepprivatewindowsoutofyourjournal = giữ cửa sổ riêng tư ngoài nhật ký: Firefox dùng tiếng Anh

macos.settings.keepssolstonerunninglocallybutstopssending = giữ solstone chạy trên máy nhưng dừng gửi tới nhật ký của bạn

macos.settings.keptonthismac = giữ trên máy mac này

macos.settings.key = khóa

macos.settings.leaveout = bỏ qua

macos.settings.localaddressnameportorhttps = địa chỉ cục bộ, tên:cổng hoặc https://...

macos.settings.lookingforyourjournalonthismac = đang tìm nhật ký của bạn trên máy mac này

macos.settings.macosisblockingalertshistorystayshere = macos đang chặn cảnh báo. lịch sử vẫn ở đây.

macos.settings.macosisblockingtheseyoucanturn = macOS đang chặn phần này. bạn có thể bật lại bất cứ lúc nào.

macos.settings.mb = { $used } MB

macos.settings.mb2 = { $storageusedmb } MB

macos.settings.microphonegain = độ lợi micrô

macos.settings.microphonepriority = ưu tiên micrô

macos.settings.mubi = mubi

macos.settings.n1minutesegments = đoạn 1 phút

macos.settings.needahandreach = cần hỗ trợ? hãy liên hệ. rất sẵn lòng giúp bạn.

macos.settings.noappsexcluded = chưa bỏ qua ứng dụng nào

macos.settings.nopatternsadded = chưa thêm mẫu nào

macos.settings.notconfigured = chưa cấu hình

macos.settings.nothingavailablerightnow = hiện chưa có gì

macos.settings.nothingmovedyourjournalwasalwayshere = không có gì bị chuyển đi. nhật ký của bạn vẫn luôn ở đây. bạn nhận ra bằng dấu nhận biết.

macos.settings.notificationhistory = lịch sử thông báo

macos.settings.notificationhistoryisntreadyinyourjournalyetupdateyourjournaltoopenithere = lịch sử thông báo chưa sẵn sàng trong nhật ký của bạn. cập nhật nhật ký để mở ở đây.

macos.settings.notifications = thông báo

macos.settings.notificationsareoffinmacossystemsettingsopensystemsettingsnotificationssolstonetoallowthem = thông báo đang tắt trong Cài đặt hệ thống của macos. mở Cài đặt hệ thống > Thông báo > solstone để cho phép.

macos.settings.notificationsareonforthismac = thông báo đang bật cho máy mac này.

macos.settings.notificationsareturnedoffforsolstone = thông báo đang tắt cho solstone

macos.settings.notificationsonthismac = thông báo trên máy mac này

macos.settings.nowebsitesleftout = chưa bỏ qua trang web nào

macos.settings.onsolstonecanreadthesebrowserswindow = đang bật: solstone đọc được tiêu đề cửa sổ của các trình duyệt này nên cửa sổ riêng tư sẽ không đi vào nhật ký của bạn.

macos.settings.openinfinder = mở trong Finder

macos.settings.openmacossystemsettings = mở Cài đặt hệ thống của macos

macos.settings.opennotificationhistory = mở lịch sử thông báo

macos.settings.opennotificationsettings = mở cài đặt thông báo

macos.settings.opensystemsettings = mở Cài đặt hệ thống

macos.settings.openyourjournaltoreadpastandunreadnotifications = mở nhật ký của bạn để đọc thông báo cũ và chưa đọc.

macos.settings.pairajournalfirsttoreadnotificationhistory = ghép nối nhật ký trước để đọc lịch sử thông báo.

macos.settings.paired = đã ghép nối ✓

macos.settings.pairing = ghép nối

macos.settings.pairinglink = liên kết ghép nối

macos.settings.pairtoajournalonanotherdevice = ghép nối với nhật ký trên thiết bị khác

macos.settings.pairtoanotherjournal = ghép nối với nhật ký khác

macos.settings.pastekeyfromyourjournal = dán khóa từ nhật ký của bạn

macos.settings.pausesync = tạm dừng đồng bộ

macos.settings.preservedsegments = đoạn đã giữ lại

macos.settings.privatebrowsing = duyệt web riêng tư

macos.settings.protectedvideo = video được bảo vệ

macos.settings.readsthewindowtitleandmatchesprivate = đọc tiêu đề cửa sổ và nhận ra cửa sổ riêng tư trong Firefox dùng tiếng Anh. Safari, Chrome, Edge và Brave không hiện chế độ riêng tư trong tiêu đề đó; tùy chọn bên dưới kiểm tra theo cách khác. không đối chiếu trình duyệt khác nên cửa sổ riêng tư của các trình duyệt đó vẫn đi vào nhật ký của bạn. để giữ mọi cửa sổ của một trình duyệt ngoài nhật ký, thêm trình duyệt đó vào danh sách ứng dụng bỏ qua.

macos.settings.recheckalldaysincludingpreviouslysynced = kiểm tra lại mọi ngày, kể cả những ngày đã đồng bộ trước đó

macos.settings.redditfacebooketc = reddit, facebook, v.v.

macos.settings.removeapp = gỡ ứng dụng

macos.settings.removepattern = gỡ mẫu

macos.settings.resyncall = đồng bộ lại tất cả

macos.settings.safari = Safari

macos.settings.segmentsarekeptonthismacuntil = các đoạn được giữ trên máy mac này cho đến khi nhật ký quay lại

macos.settings.sendtestnotification = gửi thông báo thử

macos.settings.setupguidesolstoneappinstall = hướng dẫn thiết lập: solstone.app/install

macos.settings.silencesbackgroundmusicwhennobodystalking = tắt tiếng nhạc nền khi không có ai nói

macos.settings.stopleavingout = ngừng bỏ qua

macos.settings.storagefolder = thư mục lưu trữ

macos.settings.storagesettings = cài đặt lưu trữ →

macos.settings.strongerboostcanpickupmorebackground = mức tăng mạnh hơn có thể làm lọt thêm tạp âm nền trong phòng yên tĩnh.

macos.settings.supportsolstoneapp = support@solstone.app

macos.settings.switch = chuyển

macos.settings.switched = đã chuyển ✓

macos.settings.sync = đồng bộ

macos.settings.systemsettings = Cài đặt hệ thống

macos.settings.systemsettingsnotificationssolstone = Cài đặt hệ thống → Thông báo → solstone

macos.settings.testconnection = kiểm tra kết nối

macos.settings.testrequestedforthismac = đã yêu cầu gửi thông báo thử tới máy mac này.

macos.settings.theirprivatewindowsreachyourjournal = cửa sổ riêng tư của trình duyệt đó vẫn đi vào nhật ký của bạn.

macos.settings.thisissolstoneformacosthesolstone = đây là ứng dụng solstone cho mac.{ $ws }ứng dụng solstone nhận những gì bạn chia sẻ với ứng dụng, và tất cả đi vào nhật ký của bạn.{ $ws }đã cài tại: { $value }{ $ws }tệp: { $path }{ $ws }log: { $cmd } show { $flag } '{ $value2 }' { $flag2 } { $span }{ $ws }địa chỉ nhật ký của bạn: { $value3 }{ $ws2 }nếu phần tiếp nhận không chạy, kiểm tra trang chính.{ $ws }nếu chưa đồng bộ, kiểm tra nhật ký của bạn.{ $ws }mã nguồn: { $url }

macos.settings.thisjournaldoesnthavehistoryyet = nhật ký này chưa có lịch sử.

macos.settings.thislinkisforadifferentjournal = liên kết này dành cho một nhật ký khác. chuyển sang nhật ký đó?

macos.settings.thisreadsthewindowtitleandkeeps = tùy chọn này đọc tiêu đề cửa sổ và giữ cửa sổ riêng tư của Firefox ngoài nhật ký của bạn. cửa sổ Firefox mới sẽ được giữ ngoài nhật ký trong chốc lát khi đang kiểm tra.

macos.settings.titlepatterns = mẫu tiêu đề

macos.settings.tryagain = thử lại

macos.settings.turnonbanners = bật biểu ngữ

macos.settings.turnonbannersandsound = bật biểu ngữ và âm thanh

macos.settings.unlockthismactoopenit = mở khóa máy mac này để mở.

macos.settings.unsyncedsegmentsareneverdeleted = các đoạn chưa đồng bộ không bao giờ bị xóa.

macos.settings.updateyourjournaltoreadnotificationhistory = cập nhật nhật ký của bạn để đọc lịch sử thông báo.

macos.settings.use1minutesegmentsinsteadof5 = dùng đoạn 1 phút thay vì 5 phút để kiểm thử

macos.settings.viewstatus = xem trạng thái →

macos.settings.wantsolstonesnotestoshowup = muốn thông báo của solstone hiện kèm biểu ngữ và âm thanh?

macos.settings.websitesyouleaveout = trang web bạn bỏ qua

macos.settings.whenonsegmentsyourjournalhasconfirmed = khi bật, các đoạn nhật ký đã xác nhận sẽ được chuyển vào một thư mục riêng trên máy mac này thay vì được gỡ. các đoạn đó sẽ tích lại cho đến khi bạn tự xóa.

macos.settings.where = nơi lưu

macos.settings.windowsfromtheseappsarealwaysexcluded = cửa sổ của các ứng dụng này không bao giờ được đưa vào.

macos.settings.windowtitlesareunavailable = tiêu đề cửa sổ không có sẵn

macos.settings.workingwithacodingagenthandit = đang làm việc với tác nhân lập trình? đưa ngữ cảnh này cho tác nhân.

macos.settings.x = { $value }x

macos.settings.youcanrevieworrevoketheseanytime = bạn có thể xem lại hoặc thu hồi quyền này bất cứ lúc nào trong

macos.settings.yourjournalisgettingitsownapp = nhật ký của bạn sắp có ứng dụng riêng

macos.settings.yourjournalisntreachablerightnowyourlocalalertpreferencebelowisstillsaved = hiện chưa kết nối được tới nhật ký của bạn. tùy chọn cảnh báo trên máy bên dưới vẫn được lưu.

macos.settings.yourmemoriesaresentonlytoyour = ký ức của bạn chỉ được gửi tới nhật ký đã cấu hình. không gì khác, không đi đâu khác.

macos.setup.downloadfailed = không tải xuống được.

macos.setup.downloadprogressisntavailable = không có tiến độ tải xuống.

macos.setup.localthinking = suy nghĩ trên máy

macos.setup.n15minutes = 15 phút

macos.setup.n1hour = 1 giờ

macos.setup.n30minutes = 30 phút

macos.setup.notstarted = chưa bắt đầu

macos.setup.of = { $done } / { $totalstr }

macos.setup.orpairtoajournalonanother = hoặc ghép nối với nhật ký trên thiết bị khác

macos.setup.pairinglinkplaceholder = dán liên kết ghép nối

macos.setup.speechrecognition = nhận dạng lời nói

macos.setup.thesolstoneappisalreadyconnectedto = ứng dụng solstone đã kết nối với một nhật ký.

macos.setup.thesolstoneappisalreadyfinishinganother = ứng dụng solstone đang hoàn tất một lượt thiết lập khác.

macos.setup.untiliresume = cho đến khi tôi tiếp tục

macos.setupdownloadpresentation.cancelled = đã hủy

macos.shared.sa12 = { $count ->
   *[other] từ { $count } thiết bị khác
}

macos.shared.sa3 = { $device } · { $state } · { $relative }

macos.shared.sa3state = { $device } · { $state }

macos.shared.sa3time = { $device } · { $relative }

macos.shared.sa4 = { $detail } · { $state } · { $relative }

macos.shared.sa4state = { $detail } · { $state }

macos.shared.sa4statetime = { $state } · { $relative }

macos.shared.sa4time = { $detail } · { $relative }

macos.shared.sa5 = cũng có trên

macos.solstonecaptureapp.settings = cài đặt…

macos.solstonelogsubsystem.anotherpartofsolstone = một phần khác của solstone

macos.solstonelogsubsystem.thehelperthatkeepsthemrunning = trình trợ giúp giữ các tiến trình chạy

macos.solstonelogsubsystem.theprivatenetwork = mạng riêng

macos.sources.statuson = đang bật · { $sources }

macos.sources.statuspaused = đã tạm dừng · { $sources }

macos.statushealthsummary.morewaitingcount = { $count ->
   *[other] còn { $count } mục đang chờ
}

macos.statushealthsummary.nothingislostsyncresumeswhenitsback = không mất gì · tự đồng bộ tiếp khi kết nối trở lại

macos.statushealthsummary.nothingisreachingyourjournalyet = chưa có gì đi tới nhật ký của bạn

macos.statushealthsummary.paused = đã tạm dừng ·{ $slot0 }{ $value0 }

macos.statushealthsummary.retryingthelastupload = đang thử lại lượt tải lên gần nhất

macos.statushealthsummary.segmentwaiting.plural = { $count ->
   *[other] { $count } đoạn đang chờ
}

macos.statushealthsummary.segmentwaitinghere.plural = { $count ->
   *[other] { $count } đoạn đang chờ ở đây
}

macos.statushealthsummary.segmentwaitingherekeptonthismacuntilyourjourn.plural = { $count ->
   *[other] { $count } đoạn đang chờ ở đây · giữ trên máy mac này cho đến khi nhật ký đọc được ngày đó
}

macos.statushealthsummary.segmentwaitingherenothingislostsyncresumeswhe.plural = { $count ->
   *[other] { $count } đoạn đang chờ ở đây · không mất gì, tự đồng bộ tiếp khi kết nối trở lại
}

macos.statushealthsummary.syncedto = đã đồng bộ với{ $slot0 }{ $value0 }

macos.statushealthsummary.syncresumesonceyourjournalcanreadthatday = tự đồng bộ tiếp khi nhật ký của bạn đọc được ngày đó

macos.statushealthsummary.syncresumeswhenthejournalconnectionisready = tự đồng bộ tiếp khi kết nối tới nhật ký đã sẵn sàng

macos.statushealthsummary.yourjournalisfine = nhật ký của bạn bình thường

macos.storage.nextsave = lần lưu tiếp theo sau { $minutes }:{ $seconds }

macos.terminal.heldsegments = { $count ->
   *[other] { $count } đoạn cũ chưa gửi được nên vẫn ở lại trên máy mac này
}

macos.terminal.helperfailed = phần tiếp nhận từ terminal đã dừng và không tự khởi động lại được.

macos.terminal.movefailed = hiện không chuyển được solstone cho tmux. thử lại.

macos.terminal.moveoldapp = chuyển solstone cho tmux vào

macos.terminal.reason.differentjournal = nhật ký khác

macos.terminal.reason.forbidden = nhật ký không cho phép

macos.terminal.reason.httpstatus = nhật ký trả về lỗi

macos.terminal.reason.journaltooold = nhật ký quá cũ

macos.terminal.reason.nooldpairing = không tìm thấy ghép nối cũ

macos.terminal.reason.operationconflict = cần kiểm tra xung đột

macos.terminal.reason.other = sẽ thử lại

macos.terminal.reason.paireddevicenotfound = không tìm thấy ghép nối cũ

macos.terminal.reason.protocolunsupported = nhật ký cần bản cập nhật

macos.terminal.reason.replayforbidden = đã dùng rồi

macos.terminal.reason.requestinvalid = yêu cầu không được chấp nhận

macos.terminal.reason.selfreplacement = cùng một ghép nối

macos.terminal.reason.targetconflict = đã thay thế

macos.terminal.reason.unknown = không rõ lý do

macos.terminal.unreadable = không đọc được bản ghi chuyển solstone cho tmux. liên hệ hỗ trợ và đừng xóa tệp đó.

macos.terminaltakeover.journalunreachable = không kết nối được tới nhật ký

macos.ui.accessibility = Trợ năng

macos.ui.addresses = địa chỉ

macos.ui.addthesolstoneextension = thêm tiện ích mở rộng solstone vào trình duyệt trên máy mac này. những gì bạn chia sẻ sẽ đi vào nhật ký của bạn.

macos.ui.always = luôn bật

macos.ui.browsers = trình duyệt

macos.ui.cantbesent.native.plural = { $count ->
   *[other] không gửi được { $count } đoạn
}

macos.ui.checking = đang kiểm tra

macos.ui.choose = chọn

macos.ui.chooseyourobsidianvault = chọn vault Obsidian của bạn

macos.ui.claimednotverified = tự khai, chưa xác minh

macos.ui.clear = xóa

macos.ui.configured = đã cấu hình

macos.ui.connecting = đang kết nối

macos.ui.couldntopenyour = không mở được nhật ký của bạn trong trình duyệt. thử lại.

macos.ui.devicecontrolanddata = Điều khiển thiết bị và truy cập dữ liệu

macos.ui.diagnostics = thông tin chẩn đoán

macos.ui.discarded = đã bỏ

macos.ui.error = lỗi

macos.ui.finish = hoàn tất

macos.ui.fromanotherdevice = từ thiết bị khác

macos.ui.granted = đã cấp quyền

macos.ui.howthisworks = cách hoạt động

macos.ui.installed = đã cài

macos.ui.lastupdated = , cập nhật lần cuối { $value }

macos.ui.linked = đã liên kết

macos.ui.macoshasofffor = macOS đang tắt { $value } cho solstone.

macos.ui.moveit = chuyển vào

macos.ui.movesolstonefortmux = chuyển solstone cho tmux vào đây?

macos.ui.movingsolstonefortmux = đang chuyển solstone cho tmux vào

macos.ui.newterminalhistoryfrom = lịch sử terminal mới tính từ đây, còn những gì đã có trong nhật ký vẫn ở lại ({ $reason })

macos.ui.noidentitypresented = không hiển thị danh tính

macos.ui.notchanged = không thay đổi

macos.ui.notesprogresscount = { $count ->
   *[other] { $done } / { $count } ghi chú trong nhật ký của bạn
}

macos.ui.nothingthismachas = những gì máy mac này đã giữ chưa hề đi tới nhật ký đó qua liên kết này. có thể bạn đã dán nhầm liên kết hoặc có lỗi nào đó. thử lại, hoặc liên hệ để được trợ giúp.

macos.ui.notonthismaccount = { $count ->
   *[other] { $count } mục chưa có trên máy mac này
}

macos.ui.obsidian = Obsidian

macos.ui.obsidianison = Obsidian đang bật · { $vaultname }

macos.ui.obsidianison2 = Obsidian đang bật

macos.ui.obsidianispausedyour = Obsidian đã tạm dừng. ghi chú của bạn chờ trên máy mac này.

macos.ui.obsidianneedsattention = Obsidian cần bạn xem

macos.ui.ok = ok

macos.ui.pairthisappwith = ghép nối ứng dụng này với nhật ký của bạn

macos.ui.partofthisvault = không đọc được một phần của vault này. phần còn lại của vault vẫn tiếp tục đi vào nhật ký của bạn.

macos.ui.paused = đã tạm dừng

macos.ui.pausedoreverysource = đã tạm dừng hoặc tất cả nguồn đang tắt

macos.ui.problem = sự cố: { $value }

macos.ui.relay = máy chủ chuyển tiếp

macos.ui.repair = sửa

macos.ui.repaired = đã sửa

macos.ui.screenpausedforwebsites = màn hình đã tạm dừng vì trang web bạn bỏ qua

macos.ui.solstonefortmuxis = solstone cho tmux vẫn đang được cài trên máy mac này nên phần terminal tạm thời vẫn tắt.

macos.ui.solstonefortmuxis2 = solstone cho tmux vẫn đang chạy.

macos.ui.solstoneisalreadyrunning = solstone đang chạy rồi. tìm biểu tượng trên thanh menu.

macos.ui.solstoneistheapp = solstone là ứng dụng trên thanh menu và không có lệnh nào để chạy ở đây.{ $ws }để mở ứng dụng: open -a solstone{ $ws }để dùng lệnh nhật ký, chọn "mở terminal quyền quản trị" trong menu của ứng dụng journal.

macos.ui.somenotescouldnt = một số ghi chú chưa vào được nhật ký của bạn. ứng dụng solstone sẽ thử lại vào lần khởi động lại tới.

macos.ui.somethingansweredinsteadof = một nơi khác đã phản hồi thay vì nhật ký của bạn

macos.ui.somethingansweredthismac = một nơi khác đã phản hồi máy mac này qua máy chủ chuyển tiếp, và đó không phải nhật ký đang ghép nối với máy mac này. điều này kém chắc chắn hơn kết nối trực tiếp.

macos.ui.somethingansweredthismac2 = một nơi khác đã phản hồi máy mac này tại { $address }, và đó không phải nhật ký đang ghép nối với máy mac này. đây có thể là thiết bị khác đang dùng địa chỉ đó, hoặc chính nhật ký của bạn nếu danh tính đã được đặt lại. nếu dấu nhận biết ở mục "nơi đã phản hồi" khớp với dấu mà nhật ký của bạn đang hiện, hãy ghép nối lại máy mac này.

macos.ui.somethingsolstonefortmux = không đọc được thứ solstone cho tmux để lại.

macos.ui.starting = đang khởi động…

macos.ui.systemappprotectionoverride = Ghi đè biện pháp bảo vệ hệ thống & ứng dụng

macos.ui.takesinyourtmux = nhận các phiên tmux của bạn, và tất cả đi vào nhật ký của bạn. cần có tmux trên máy mac này, và hoạt động trong mọi phiên terminal, kể cả khi bạn SSH vào máy mac này.

macos.ui.terminal = terminal

macos.ui.terminalpaused = terminal: đã tạm dừng

macos.ui.terminalrunning = terminal: đang chạy

macos.ui.terminalstoppedbyan = terminal: đã dừng vì lỗi, đang khởi động lại

macos.ui.terminaltmuxisnt = terminal: chưa cài tmux

macos.ui.thatfolderisnt = thư mục đó không phải vault Obsidian nên chưa gửi gì.

macos.ui.thecheckofyour = việc kiểm tra dấu nhận biết của nhật ký không hoàn tất. điều đó không có nghĩa hai dấu không khớp.

macos.ui.thejournalrunningon = ứng dụng solstone không xác nhận được nhật ký này là của bạn.

macos.ui.therecordofmoving = không đọc được bản ghi chuyển solstone cho tmux: { $path }. liên hệ hỗ trợ và đừng xóa tệp đó.

macos.ui.thesolstoneappcan = ứng dụng solstone không đọc được vault này. kiểm tra xem thư mục còn ở đó không và kiểm tra quyền truy cập trong Cài đặt hệ thống, mục Quyền riêng tư & Bảo mật.

macos.ui.thesolstoneappcouldn = ứng dụng solstone không đọc được thư mục đó. kiểm tra quyền truy cập trong Cài đặt hệ thống, mục Quyền riêng tư & Bảo mật.

macos.ui.thesolstoneapptakes = ứng dụng solstone nhận ghi chú trong một vault trên máy mac này. tất cả đi vào nhật ký của bạn, rồi từng ghi chú khi bạn sửa. vault của bạn vẫn giữ nguyên.

macos.ui.thesolstoneextensionshows = tiện ích mở rộng solstone cũng hiện các biểu tượng đó trên thanh công cụ trình duyệt, cho những gì bạn chia sẻ từ trình duyệt đó.

macos.ui.thesolstoneextensionworks = tiện ích mở rộng solstone chạy trên Chrome, Edge, Firefox và Safari.

macos.ui.thesolstonefortmux = mục khởi động cùng máy của solstone cho tmux trên máy mac này không phải do solstone cài nên không thay đổi gì.

macos.ui.thisappisnt = ứng dụng này chưa ghép nối nên chưa có gì đi vào nhật ký cho đến khi bạn ghép nối.

macos.ui.thisfoldersname = không dùng được tên thư mục này. đổi tên rồi thử lại.

macos.ui.thismovessolstonefor = thao tác này chuyển solstone cho tmux vào ứng dụng này, và solstone cho tmux sẽ dừng vĩnh viễn. những gì còn đang chờ sẽ đi vào nhật ký qua ứng dụng này, và mọi thứ không chuyển được vẫn ở lại trên máy mac này.

macos.ui.thisneedsattentionplease = cần bạn xem: liên hệ hỗ trợ

macos.ui.toolargecount = { $count ->
   *[other] { $count } mục quá 4 MB, chưa gửi
}

macos.ui.turningthisoffremoves = tắt mục này không gỡ gì khỏi nhật ký của bạn.

macos.ui.turnoff = tắt

macos.ui.unknownjournalseenat = gặp nhật ký không rõ tại { $address }

macos.ui.unknownjournalseenthrough = gặp nhật ký không rõ qua máy chủ chuyển tiếp

macos.ui.vaultsonthismac = vault trên máy mac này

macos.ui.viewdetails = xem chi tiết

macos.ui.waiting = đang chờ: { $answer }

macos.ui.waitingforajournal = đang chờ bản cập nhật nhật ký. ghi chú của bạn chờ trên máy mac này.

macos.ui.waitingtosynccount = { $count ->
   *[other] { $count } mục đang chờ đồng bộ
}

macos.ui.whatanswered = nơi đã phản hồi

macos.ui.yourcurrentpairingstays = ghép nối hiện tại vẫn được giữ nguyên. những gì máy mac này đã giữ chưa hề đi tới nhật ký đó qua liên kết này.

macos.ui.yourjournalalreadyhas = nhật ký của bạn đã có một vault tên { $vault } { $from }{ $when }. nếu tiếp tục, thay đổi từ cả hai thiết bị đều đi vào nhật ký của bạn.

macos.updatestabview.unknown = không rõ

macos.upload.invalidurl = URL không hợp lệ

macos.upload.notconfigured = chưa cấu hình

macos.uploadclient.cantreachyourjournalatthisaddresscheckthatits = không kết nối được tới nhật ký tại địa chỉ này. kiểm tra xem nhật ký có đang chạy và kết nối được không.

macos.uploadclient.connectiontimedout = hết thời gian chờ kết nối

macos.uploadclient.couldntpreparefilesforupload = không chuẩn bị được tệp để tải lên

macos.uploadclient.invalidjournalresponse = nhật ký trả về phản hồi không hợp lệ

macos.uploadclient.journalerror = lỗi nhật ký ({ $value0 })

macos.uploadclient.journalnotfound = không tìm thấy nhật ký

macos.uploadclient.nofilestoupload = không có tệp nào để tải lên

macos.uploadclient.nointernetconnection = không có kết nối internet

macos.uploadclient.uploadexceedsjournallimits = bản tải lên vượt giới hạn của nhật ký

macos.webtile.bar.more = tùy chọn khác

macos.webtile.bar.reload = tải lại

macos.webtile.busy = có quá nhiều ô đang mở trên nhật ký của bạn. đóng bớt ô không dùng hoặc thử lại sau.

macos.webtile.cantopen = hiện không mở được ô này. thử lại sau một lát.

macos.webtile.closed = ô này đã đóng. mở lại từ trang chính nếu vẫn còn.

macos.webtile.menu.manage = quản lý trong mục ô

macos.webtile.menu.reload = tải lại ô

macos.webtile.offline = hiện chưa kết nối được tới nhật ký của bạn. kết nối lại để mở ô này.

macos.companion.accessibility.add.detail = thêm trình duyệt của bạn và chọn Luôn luôn thay vì Hỏi trước.

macos.companion.accessibility.add.title = nhấp +, chọn solstone, rồi chọn "Chọn ứng dụng"

macos.companion.accessibility.allowed.title = đã cho phép truy cập trình duyệt

macos.companion.accessibility.browsers.detail = nhấp ⓘ bên cạnh solstone, thêm trình duyệt còn thiếu, và chọn Luôn luôn thay vì Hỏi trước.

macos.companion.accessibility.browsers.title = đặt { $browsers } thành Luôn luôn

macos.companion.accessibility.drag.detail = bật solstone nếu đã có trong { $list }, hoặc thả ứng dụng vào đó.

macos.companion.accessibility.drag.title = kéo solstone vào danh sách ở trên

macos.companion.accessibility.legacy.allowed.title = đã cho phép { $list }

macos.companion.automation.title = bật Ghi chú bên dưới solstone

macos.companion.back = quay lại solstone

macos.companion.browser.allowed.a11y = { $browser }, đã cho phép

macos.companion.browser.pending.a11y = { $browser }, chưa cho phép

macos.companion.continue.detail = quay lại solstone để tiếp tục.

macos.companion.copyapppath = sao chép đường dẫn ứng dụng

macos.companion.copyapppath.hint = trong hộp chọn ứng dụng, nhấn ⇧⌘G rồi dán.

macos.companion.dragchip.a11y = kéo solstone vào danh sách ở trên

macos.companion.dragchip.hint = kéo lên

macos.companion.files.title = bật các thư mục bạn muốn bên dưới solstone

macos.companion.mic.allowed.title = đã cho phép micrô

macos.companion.mic.title = bật solstone bên dưới Micrô

macos.companion.photos.allowed.title = đã cho phép truy cập ảnh

macos.companion.photos.title = cho phép Truy cập đầy đủ cho solstone bên dưới Ảnh

macos.companion.reopensolstone = mở lại solstone

macos.companion.returntosolstone = quay lại solstone

macos.companion.screen.allowed.detail = mở lại solstone để nội dung trên màn hình đi vào nhật ký của bạn.

macos.companion.screen.allowed.title = đã cho phép ghi màn hình

macos.companion.screen.drag.detail = bật solstone nếu đã có trong Bản ghi âm thanh hệ thống & màn hình, hoặc thả ứng dụng vào đó.

macos.companion.screen.drag.title = kéo solstone vào danh sách phía trên

macos.companion.screen.picker.detail = dùng nút + phía trên nếu solstone chưa có trong danh sách.

macos.companion.screen.picker.title = bật solstone trong danh sách phía trên

macos.companion.systemaudio.allowed.title = đã cho phép âm thanh máy tính

macos.companion.systemaudio.drag.detail = bật solstone nếu đã có trong Chỉ bản ghi âm thanh hệ thống, hoặc thả ứng dụng vào đó.

macos.companion.systemaudio.drag.title = kéo solstone vào danh sách phía dưới

macos.companion.systemaudio.picker.detail = dùng nút + phía dưới nếu solstone chưa có trong danh sách.

macos.companion.systemaudio.picker.title = bật solstone trong danh sách phía dưới

macos.copy.settingspermissionsenablesystemaudio = bật âm thanh máy tính

macos.copy.settingspermissionssystemaudiodenied = âm thanh máy tính đang tắt trong Cài đặt hệ thống. cho phép solstone bên dưới Chỉ bản ghi âm thanh hệ thống.

macos.copy.settingspermissionssystemaudioexplainer = cấp quyền để âm thanh máy mac phát đi vào nhật ký của bạn.

macos.copy.setupaudioexplainer = micrô và âm thanh máy tính vẫn tắt cho đến khi bạn bật. những gì bạn bật sẽ đi vào nhật ký của bạn.

macos.copy.setupaudioturnon = bật âm thanh

macos.desktopshellmodel.computersoundisoffforthesolstoneapp = âm thanh máy tính đang tắt cho ứng dụng solstone.

macos.desktopshellmodel.thesolstoneappneedscomputersoundaccess = ứng dụng solstone cần quyền truy cập âm thanh máy tính.

macos.desktopshellmodel.withactivity = kèm hoạt động

macos.local.createmenu = tạo nhật ký của bạn…

macos.local.home = cho ký ức của bạn một mái nhà

macos.local.homeconnected = nhật ký của bạn đã kết nối

macos.local.homefilling = ký ức của bạn đang vào nhật ký

macos.local.homeinvite = bật một nguồn lúc nào cũng được. những gì đi vào sẽ chờ trên máy mac này cho đến khi bạn có nhật ký.

macos.local.homeleft = { $count ->
   *[other] còn { $count } mục chưa vào nhật ký
}

macos.local.homewaiting = { $count ->
   *[other] { $count } ký ức đang chờ nhật ký của bạn
}

macos.local.homewaitingline = khi nhật ký của bạn đã kết nối, những gì đang chờ sẽ đi vào. nhật ký bạn tạo tại đây sẽ nằm trên máy mac này.

macos.companion.screen.allowed.detail.screenoff = mở lại solstone để ứng dụng có thể tạm dừng cho cả trang web phát trực tuyến. ứng dụng sẽ không bắt đầu nhận nội dung màn hình của bạn.
