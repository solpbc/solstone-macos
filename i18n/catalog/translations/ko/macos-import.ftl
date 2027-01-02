macos.about.apublicbenefitcorporationyourdatais = public benefit corporation(콜로라도주법상 공익 목적 영리회사)입니다. 법적 구속력이 있는 확약에 따라 내 데이터는 결코 판매되지 않습니다.

macos.about.bysolpbc.mark = 제작: { $company }

macos.about.copied = 복사됨

macos.about.displayaged = { $line } · 마지막으로 확인됨: { $age }

macos.about.displayappname = solstone macos 앱

macos.about.displayjournalname = 저널

macos.about.displayunknown = { $name } 버전을 알 수 없음

macos.about.displayversion = { $name } { $version }

macos.about.solstone = solstone

macos.about.solstoneapp = solstone.app

macos.about.sourcecodeongithub = github의 소스 코드

macos.aboutpresentation.journalversionunknown = 저널 버전을 알 수 없음

macos.agents.automationwarning = 직접 입력하는 세션에만 사용하세요. 여기에서 다른 도구가 { $agent }의 실행을 제어하거나 래핑한다면 사용하지 마세요. 자동으로 입력된 내용도 직접 입력한 내용과 똑같아 보이기 때문입니다.

macos.agents.checking = 세션 확인 중…

macos.agents.checkingdetail = { $agent } 세션을 확인하는 중…

macos.agents.choicehelper = "계속 켜 두기"를 선택하면 기존 기록이 내 저널에 들어가고, 새 세션을 위해 소스가 계속 켜져 있습니다. "한 번만 가져오기"를 선택하면 기존 기록을 한 번 가져오고 소스는 꺼진 상태로 유지됩니다.

macos.agents.claudecode.takesin = solstone 앱은 Claude Code에 입력한 내용을 그 직전의 답변과 함께 받고, 세션에 30분 동안 활동이 없으면 그 세션의 마지막 답변도 받습니다. 이 모든 것은 내 저널에 들어갑니다. 도구 출력과 비대화형 세션 또는 SDK 세션은 제외됩니다. Claude Code가 보관하는 대화 기록보다 오래된 프롬프트는 답변 없이 들어옵니다.

macos.agents.codex.takesin = solstone 앱은 Codex에 입력한 내용을 그 직전의 답변과 함께 받고, 세션에 30분 동안 활동이 없으면 그 세션의 마지막 답변도 받습니다. 이 모든 것은 내 저널에 들어갑니다. 도구 출력과 비대화형 세션 또는 SDK 세션은 제외됩니다.

macos.agents.importing = 기록 가져오는 중…

macos.agents.importingdetail = { $agent } 기록을 가져오는 중…

macos.agents.importonce = 한 번만 가져오기

macos.agents.keepon = 계속 켜 두기

macos.agents.paused = solstone 앱이 일시 중지된 동안 이 소스도 일시 중지됩니다.

macos.agents.staysinjournal = 이 소스를 꺼도 이미 내 저널에 있는 것은 그대로 남습니다.

macos.agents.syncpausedsubline = 동기화 일시 중지됨

macos.agents.trouble = { $agent } 세션에 문제가 있습니다. { $agent } 세션 로그를 읽을 수 있는지, 내 저널에 연결할 수 있고 내 저널이 최신 상태인지 확인한 다음 다시 시도하세요.

macos.agents.troublesub = 완료하지 못함

macos.agents.turnoff = 끄기

macos.agents.waiting = { $count ->
   *[other] { $display }개 동기화 대기 중
}

macos.app.allgoodonsyncedto = 모두 정상 · 켜짐, { $journalslot }에 동기화됨

macos.app.cantreachyourjournalrightnow = 지금 내 저널에 연결할 수 없습니다

macos.app.cantsyncovertheinternetyet = 아직 인터넷을 통해 동기화할 수 없습니다

macos.app.catchingupcount = { $count ->
   *[other] 밀린 작업 처리 중 · 구간 { $count }개 중 { $checked }개 확인
}

macos.app.catchingupretryinganupload = 밀린 작업 처리 중 · 업로드 다시 시도 중

macos.app.catchingupsendingthelatest = 밀린 작업 처리 중 · 최신 항목 보내는 중

macos.app.connectionunavailable = 연결을 사용할 수 없음

macos.app.couldntaddthistoyourjournal = 내 저널에 추가하지 못했습니다

macos.app.couldntsetup = { $value }: 설정하지 못함({ $reason })

macos.app.couldntunderstandyourjournal = 내 저널의 응답을 이해하지 못했습니다

macos.app.dago = { $value }일 전

macos.app.finishsettingupinthejournalapp = 저널 앱에서 초기 설정을 마치세요. 준비되면 내 저널이 여기에 표시됩니다

macos.app.firstlastrepeat = { $value } · 처음 { $value2 } · 마지막 { $value3 } · 반복 { $value4 }회

macos.app.hago = { $value }시간 전

macos.app.invalidjournaladdress = 잘못된 저널 주소

macos.app.journalappbuildistoooldfor = 저널 앱 빌드가 너무 오래되어 디스크에 있는 저널을 찾을 수 없음

macos.app.journalconnectionerror = 저널 연결 오류

macos.app.journalhealthyonthismac = 이 mac의 저널이 정상입니다

macos.app.mago = { $value }분 전

macos.app.minago.native = { $value0 }분{ $slot0 }전

macos.app.noacquireravailable = 사본을 가져오는 프로그램을 사용할 수 없음

macos.app.nothingtoaddyet = 아직 추가할 것이 없습니다

macos.app.openjournalsettings = 저널 설정 열기

macos.app.openyourjournalpaneltoconnectthis = 이 mac을 다시 연결하려면 내 저널 패널을 여세요

macos.app.pageshuman = solstone 일시 중지됨

macos.app.pairedbutthelocalconnectioncouldnt = 페어링되었지만 로컬 연결을 시작하지 못했습니다

macos.app.pairedbutthismaccouldntread = 페어링되었지만 이 mac이 페어링 정보를 읽지 못했습니다

macos.app.pairinglinkismalformed = 페어링 링크의 형식이 잘못되었습니다

macos.app.pairingmismatch = 페어링한 저널과 일치하지 않습니다

macos.app.pairingwasrevokedpairagaintoreconnect = 페어링이 철회되었습니다. 다시 연결하려면 다시 페어링하세요.

macos.app.ready = { $value }: 준비됨

macos.app.relinkinjournalsettingstoresume = 동기화를 재개하려면 저널 설정에서 다시 페어링하세요.

macos.app.repairedatlaunch = { $value }: 실행할 때 복구됨

macos.app.segmentkeptonthismac.native.plural = { $count ->
   *[other] 구간 { $count }개가 이 mac에 보관되어 있습니다
}

macos.app.segmentsonthismac = 이 mac에 있는 구간

macos.app.settings = 설정… · { $value }

macos.app.settingschangedstartingover = 설정이 변경되어 처음부터 다시 시작합니다

macos.app.settingslastdeliverynotlinked = 내 저널이 페어링되어 있지 않습니다

macos.app.setupconnectingtoyourjournal = 내 저널에 연결하는 중…

macos.app.setupvalue = { $brandnames } 준비됨

macos.app.solstoneispaused = solstone이 일시 중지되었습니다

macos.app.solstonejournallinkneedsattention = solstone · 저널 연결 확인 필요

macos.app.synccheckcomplete = 동기화 확인 완료

macos.app.synchasntcheckedyet = 아직 동기화를 확인하지 않음

macos.app.syncingtoyourjournal = 내 저널에 동기화하는 중

macos.app.syncingtoyourjournal2 = 내 저널에 동기화하는 중…

macos.app.syncpaused = 동기화 일시 중지됨

macos.app.thispairinglinkcontainsanaddressthat = 이 페어링 링크에 직접 페어링에 사용할 수 없는 주소가 들어 있습니다. 내 저널에서 새 링크를 받아 다시 시도하세요.

macos.app.waitingforaconnection = 연결을 기다리는 중

macos.app.waitingforadirectnetworkrouteor = 직접 네트워크 경로나 릴레이 연결을 기다리는 중

macos.app.waitingtoretry = 재시도 대기 중

macos.app.yourjournalcouldntread = 내 저널이 { $value } 날짜를 읽지 못했습니다

macos.app.yourjournalisnttakingthisin = 내 저널이 이 항목을 받지 않고 있습니다

macos.app.yourjournalneedsanewlink = 내 저널에 새 링크가 필요합니다

macos.app.yourjournalrefusedthissync = 내 저널이 이 동기화를 거부했습니다.

macos.dashboardlock.browser = 브라우저에서 연 페이지는 저널 PIN도 설정한 경우에만 잠깁니다.

macos.dashboardlock.disable = 이 mac에서 대시보드 잠금 끄기

macos.dashboardlock.enable = 이 mac에서 대시보드 잠금 켜기

macos.dashboardlock.heading = 대시보드 잠금

macos.dashboardlock.locked = 내 저널의 대시보드가 잠겨 있습니다

macos.dashboardlock.note = 이 mac의 solstone 앱에 있는 저널 창에 적용됩니다. Touch ID, apple watch 또는 mac 암호를 사용합니다. 브라우저에서 연 페이지는 저널 PIN도 설정한 경우에만 잠깁니다.

macos.dashboardlock.note.notouchid = 이 mac의 solstone 앱에 있는 저널 창에 적용됩니다. mac 암호를 사용합니다. 브라우저에서 연 페이지는 저널 PIN도 설정한 경우에만 잠깁니다.

macos.dashboardlock.password = mac 암호로 잠금 해제

macos.dashboardlock.paused = 대시보드 잠금이 켜져 있지만 지금은 이 mac에 로그인 암호가 없어 이 앱이 대시보드를 잠글 수 없습니다. 저널 PIN을 설정했다면 저널 PIN은 여전히 대시보드를 잠급니다. 시스템 설정에서 암호를 설정하거나, 여기에서 대시보드 잠금을 끄세요.

macos.dashboardlock.retry = 잠금 해제가 끝나지 않았습니다. 다시 시도하세요.

macos.dashboardlock.settings = 기기 설정 열기

macos.dashboardlock.setup = 여기에서 기기 잠금 해제를 사용하려면 시스템 설정에서 mac 암호를 설정하세요. 내 저널의 설정에서 저널 PIN을 설정할 수도 있습니다.

macos.dashboardlock.togglefailed = 대시보드 잠금을 변경하지 못했습니다. 다시 시도하세요.

macos.dashboardlock.touch = Touch ID 또는 mac 암호로 잠금 해제

macos.dashboardlock.turnoff = 대시보드 잠금 끄기

macos.dashboardlock.unavailable = 기기 잠금 해제를 사용할 수 없습니다. 다시 시도하거나 시스템 설정을 여세요.

macos.dashboardlock.unlock = 내 저널의 대시보드 잠금 해제

macos.deck.discovery.eyebrow = 이 mac에서 찾음

macos.deck.discovery.obsidian.many.plural = { $count ->
   *[other] 보관함 { $count }개를 내 저널에 추가할 준비가 되었습니다.
}

macos.deck.discovery.obsidian.one = { $vault } 보관함을 내 저널에 추가할 준비가 되었습니다.

macos.deck.discovery.turnon = 켜기

macos.deck.quiet.a11y.collapse = 백그라운드에서 실행 중인 소스 숨기기

macos.deck.quiet.a11y.collapse.background = 백그라운드 소스 숨기기

macos.deck.quiet.a11y.expand = 백그라운드에서 실행 중인 소스 표시

macos.deck.quiet.a11y.expand.background = 백그라운드 소스 표시

macos.deck.quiet.heading = { $count ->
   *[other] 백그라운드에서 실행 중({ $count })
}

macos.deck.quiet.heading.background = { $count ->
   *[other] 백그라운드({ $count })
}

macos.deck.tile.a11y.hint = 이 타일을 엽니다

macos.deck.tile.a11y.kind = 타일

macos.deck.tile.a11y.moved = { $count }개 중 { $position }번째로 옮김

macos.deck.tile.menu.earlier = 앞으로 옮기기

macos.deck.tile.menu.later = 뒤로 옮기기

macos.deck.tile.menu.unpin = 홈에서 제거

macos.deck.tile.offline = 연결되면 열림

macos.deck.tile.origin.agent = 만든 에이전트: { $agent }

macos.deck.tile.origin.file = 파일에서 추가됨

macos.deck.tile.origin.record = 게시자: @{ $handle }

macos.deck.tile.origin.record.nohandle = 공개 타일

macos.deck.unpinfailed = 이 타일을 제거하지 못했습니다. 다시 시도하세요.

macos.desktop.shared.about.opensourcelocalfirst = 오픈 소스, 로컬 우선.

macos.desktop.shared.about.pendingsettingstab = 저널

macos.desktop.shared.about.setupwelcomebody1 = solstone 앱은 앱에 공유한 것을 받고, 그 모두가 내 저널에 들어갑니다.

macos.desktop.shared.about.textcontent = 복사

macos.desktop.shared.about.textcontent2 = 복사하지 못했습니다. 텍스트를 선택한 다음 복사하세요.

macos.desktop.shared.app.aboutsolstone = solstone 정보

macos.desktop.shared.app.emptytext = 아직 없음

macos.desktop.shared.app.justnow = 방금

macos.desktop.shared.app.microphonemodeoff = 꺼짐

macos.desktop.shared.app.notpaired = 페어링되지 않음

macos.desktop.shared.app.offlinetitle = 내 저널에 연결할 수 없습니다

macos.desktop.shared.app.settingsdiagnosticson = 켜짐

macos.desktop.shared.app.sourcestitle = 소스

macos.desktop.shared.copy.checkagain = 다시 확인

macos.desktop.shared.copy.choosedevice = 기기 선택

macos.desktop.shared.copy.decidingtitle = 선택 저장 중

macos.desktop.shared.copy.decisionrefusedbody = 내 저널이 이 선택을 적용하지 못했습니다. 현재 연결은 여전히 작동합니다.

macos.desktop.shared.copy.decisionrefusedtitle = 선택 확인 필요

macos.desktop.shared.copy.decisionunknownbody = 내 저널에서 아직 결과를 확인해 주지 않았습니다.

macos.desktop.shared.copy.decisionunknowntitle = 선택 확인 중

macos.desktop.shared.copy.deferchoice = 지금 안 함

macos.desktop.shared.copy.journalmarkconfirmbutton = 예, 내 저널입니다

macos.desktop.shared.copy.journalmarkconfirmquestion = 내 저널의 표식과 일치합니까?

macos.desktop.shared.copy.journalmarkmismatchbutton = 일치하지 않습니다

macos.desktop.shared.copy.journalmarkunverifiedcancelbutton = 페어링 취소

macos.desktop.shared.copy.journalmarkunverifiedcontinuebutton = 그래도 계속

macos.desktop.shared.copy.journalmarkunverifiedtitle = 확인하지 못했습니다

macos.desktop.shared.copy.keepboth = 둘 다 유지

macos.desktop.shared.copy.listunavailablebody = 내 저널의 기기를 불러오지 못했습니다. 내 저널에 연결할 수 있을 때 다시 시도하세요.

macos.desktop.shared.copy.listunavailabletitle = 기기 목록을 사용할 수 없음

macos.desktop.shared.copy.menubarbrowsersnoneconnected = 브라우저 · 지금 연결된 것 없음

macos.desktop.shared.copy.menubarbrowsersoff = 브라우저 · 꺼짐

macos.desktop.shared.copy.offlinebody = 전송 대기 중인 것은 이 기기에 남습니다. 내 저널에 연결할 수 있을 때 다시 시도하세요.

macos.desktop.shared.copy.pickerempty = 페어링된 다른 기기 없음

macos.desktop.shared.copy.replaceconfirmbody = 선택한 기기가 내 저널에서 쓰던 이름과 기록을 이 기기가 이어받습니다. 선택한 기기는 내 저널에 접근할 수 없게 됩니다.

macos.desktop.shared.copy.replaceconfirmtitle.argument = "{ $selecteddevicelabel }" 기기를 교체하시겠습니까?

macos.desktop.shared.copy.replaceconfirmtitlefallback = 선택한 기기를 교체하시겠습니까?

macos.desktop.shared.copy.replacedevice = 기기 교체

macos.desktop.shared.copy.replaceofferbody = 둘 다 유지하거나, 이 기기로 교체할 기기를 선택할 수 있습니다.

macos.desktop.shared.copy.replaceoffertitle = 이 기기로 내 기기 중 하나를 교체하는 것입니까?

macos.desktop.shared.copy.settingsjournalopen = 저널 열기

macos.desktop.shared.copy.settingslogexportsave = 사본 저장…

macos.desktop.shared.copy.settingslogexporttitle = 최근 로그

macos.desktop.shared.copy.settingstabattentiona11y = 확인 필요

macos.desktop.shared.copy.settingstabupdatesdonea11y = solstone이 최신 버전입니다

macos.desktop.shared.copy.setupapplabel = solstone 앱

macos.desktop.shared.copy.setupback = 뒤로

macos.desktop.shared.copy.setupconnectedtoyourjournal = 내 저널에 연결됨

macos.desktop.shared.copy.setupcontinue = 계속

macos.desktop.shared.copy.setupjournalcardheading = 내 저널

macos.desktop.shared.copy.setupmicrophoneheadline = 내 대화 공유

macos.desktop.shared.copy.setupopenyourjournal = 내 저널 열기

macos.desktop.shared.copy.setupscreenframecaption = 조금 전의 내 화면

macos.desktop.shared.copy.setupwelcomebody2 = 내 저널은 언제나 비공개이며, 오직 나만의 것입니다.

macos.desktop.shared.copy.setupwindowtitle = solstone 초기 설정

macos.desktop.shared.copy.sourcesbrowserconnectednow = 지금 연결됨

macos.desktop.shared.copy.sourcesbrowserdiscard = 내 저널에 들어가지 않을 페이지 버리기

macos.desktop.shared.copy.sourcesbrowserdiscardcommit = 페이지 버리기

macos.desktop.shared.copy.sourcesbrowserdiscardconfirm = 내 저널이 연결되어 있어도 내 저널에 들어가지 않을 브라우저 페이지가 이 기기에서 삭제됩니다.

macos.desktop.shared.copy.sourcesbrowserheld = 지금은 새 브라우저 페이지를 받지 않습니다.

macos.desktop.shared.copy.sourcesbrowserpages = 브라우저 페이지

macos.desktop.shared.copy.storageunavailablebody = 이 기기가 저장해 둔 연결을 읽지 못했습니다. 전송 대기 중인 것은 제거되지 않았습니다.

macos.desktop.shared.copy.storageunavailabletitle = 저장된 연결을 사용할 수 없음

macos.desktop.shared.copy.targetmissingbody = 그 기기는 더 이상 내 저널의 목록에 없습니다. 다른 기기를 선택하거나 둘 다 유지하세요.

macos.desktop.shared.copy.targetmissingtitle = 기기를 더 이상 사용할 수 없음

macos.desktop.shared.copy.technicaldetails = 기술 세부 정보

macos.desktop.shared.copy.tryagain = 다시 시도

macos.desktop.shared.settings.add = 추가

macos.desktop.shared.settings.alignitems = 시작

macos.desktop.shared.settings.excludedapps = 제외한 앱

macos.desktop.shared.settings.gethelp = 도움 받기

macos.desktop.shared.settings.help = 도움말

macos.desktop.shared.settings.reportaproblem = 문제 신고

macos.desktop.shared.settings.severity = 정상

macos.desktop.shared.settings.textcontent = 다시 시도

macos.desktop.shared.settings.updates = 업데이트

macos.desktop.shared.settings.windowtitles = 창 제목

macos.desktop.shared.setup.cancel = 취소

macos.desktop.shared.setup.pair = 페어링

macos.desktop.shared.setup.startatlogin = 로그인 시 시작

macos.desktop.shared.setup.wizardpausefailure = 일시 중지

macos.desktop.shared.setup.wizardpausefailure2 = 재개

macos.desktop.shared.updates.automaticupdates = 자동 업데이트

macos.desktop.shared.updates.checkforupdatesautomatically = 자동으로 업데이트 확인

macos.desktop.shared.updates.checknow = 지금 확인

macos.desktop.shared.updates.dismiss = 닫기

macos.desktop.shared.updates.download = 다운로드

macos.desktop.shared.updates.downloadupdatesinthebackground = 백그라운드에서 업데이트 다운로드

macos.desktop.shared.updates.everyday = 매일

macos.desktop.shared.updates.everymonth = 매월

macos.desktop.shared.updates.everyweek = 매주

macos.desktop.shared.updates.howoften = 확인 주기

macos.desktop.shared.updates.nevercheckedforupdates = 업데이트를 확인한 적 없음

macos.desktop.shared.updates.textcontent = 온라인에서 전체 업데이트 내용 보기

macos.desktop.shared.updates.whatsnew = 새로운 기능

macos.desktopactivitysource.activitycouldntbesavedcheckfreespaceonthismac = 활동을 저장하지 못했습니다. 이 mac의 남은 공간을 확인하세요.

macos.desktopactivitysource.activityisoff = 활동이 꺼져 있습니다

macos.desktopactivitysource.activityison = 활동이 켜져 있습니다

macos.desktopactivitysource.activityispaused = 활동이 일시 중지되었습니다

macos.desktopglance.connected = 연결됨 ·{ $slot0 }{ $value0 }

macos.desktopglance.connectedallcaughtup = 연결됨 · 밀린 항목 없음

macos.desktopimportpage.addspdfsaudioimagesandtextyouchoosehereordrop = 여기에서 선택하거나 이 창에 끌어다 놓은 파일을 모두 추가합니다. 어떤 파일인지는 내 저널이 알아냅니다.

macos.desktopimportpage.allimporthistory = 내 저널의 전체 가져오기 기록

macos.desktopimportpage.applenotes.button = Apple 메모에서 가져오기

macos.desktopimportpage.applenotes.checkagain = 모든 메모 다시 확인

macos.desktopimportpage.applenotes.degraded.plural = { $count ->
   *[other] 메모 { $count }개를 일반 텍스트로 읽었습니다.
}

macos.desktopimportpage.applenotes.empty = Apple 메모에서 메모를 찾지 못했습니다.

macos.desktopimportpage.applenotes.heading = Apple 메모

macos.desktopimportpage.applenotes.lockedskipped.plural = { $count ->
   *[other] 잠긴 메모 { $count }개를 제외했습니다.
}

macos.desktopimportpage.applenotes.onlylocked = Apple 메모에서 잠긴 메모만 찾았습니다.

macos.desktopimportpage.applenotes.opensettings = 자동화 설정 열기

macos.desktopimportpage.applenotes.packaging = 내 저널에 넣을 메모 준비 중…

macos.desktopimportpage.applenotes.permissiondenied = 시스템 설정에서 solstone 앱이 Apple 메모를 읽도록 허용한 다음 다시 시도하세요.

macos.desktopimportpage.applenotes.preparefailed = Apple 메모 가져오기를 준비하지 못했습니다. 다시 시도하세요.

macos.desktopimportpage.applenotes.readfailed = Apple 메모를 읽지 못했습니다. 이 mac에서 Apple 메모를 연 다음 다시 시도하세요.

macos.desktopimportpage.applenotes.reading = Apple 메모 읽는 중…

macos.desktopimportpage.applenotes.readingcount = Apple 메모 읽는 중({ $total }개 중 { $done }개)…

macos.desktopimportpage.applenotes.subtitle = 이 mac의 Apple 메모에 있는 메모와 본문 속 이미지를 내 저널로 가져옵니다. 잠긴 메모, PDF, 체크 표시, 오디오 전사문은 제외됩니다.

macos.desktopimportpage.applenotes.uptodate = 마지막으로 가져온 뒤 변경된 것이 없습니다.

macos.desktopimportpage.cancelitem = { $name } 취소

macos.desktopimportpage.checkingcompletefile = 전체 파일 확인 중

macos.desktopimportpage.checkingfile = 파일 확인 중

macos.desktopimportpage.checkingyourjournal = 내 저널을 확인하고 있습니다.

macos.desktopimportpage.choosefiles = 파일 선택…

macos.desktopimportpage.couldntreadimportsonthisdevicenothinghasbeenr = 이 기기의 가져오기 항목을 읽지 못했습니다. 제거된 것은 없습니다. 다시 불러오려면 다시 시도하세요.

macos.desktopimportpage.discovery.a11ydismiss = { $name } 무시

macos.desktopimportpage.discovery.a11yimport = { $name } 가져오기

macos.desktopimportpage.discovery.a11yimportblogger = { $name }에서 Blogger 가져오기

macos.desktopimportpage.discovery.a11yimportkeep = { $name }에서 Google Keep 가져오기

macos.desktopimportpage.discovery.a11yimportkeepblogger = { $name }에서 Google Keep과 Blogger 가져오기

macos.desktopimportpage.discovery.a11yrecover = { $name } 다시 표시

macos.desktopimportpage.discovery.a11yreveal = Finder에서 { $name } 보기

macos.desktopimportpage.discovery.actioncancel = 취소

macos.desktopimportpage.discovery.actioncheckagain = 다시 확인

macos.desktopimportpage.discovery.actioncheckanother = 다른 폴더 확인…

macos.desktopimportpage.discovery.actioncheckdefault = { $folder } 폴더 확인

macos.desktopimportpage.discovery.actionchecknow = 지금 확인

macos.desktopimportpage.discovery.actionchooseanother = 다른 폴더 선택…

macos.desktopimportpage.discovery.actionchoosefolder = 폴더 선택…

macos.desktopimportpage.discovery.actionchooselocal = 로컬 폴더 선택…

macos.desktopimportpage.discovery.actionclose = 결과 닫기

macos.desktopimportpage.discovery.actiondismiss = 무시

macos.desktopimportpage.discovery.actionerror = 이 단계를 완료하지 못했습니다. 다시 시도하세요.

macos.desktopimportpage.discovery.actionimport = 가져오기…

macos.desktopimportpage.discovery.actionimportblogger = Blogger 가져오기…

macos.desktopimportpage.discovery.actionimportkeep = Google Keep 가져오기…

macos.desktopimportpage.discovery.actionimportkeepblogger = Google Keep과 Blogger 가져오기…

macos.desktopimportpage.discovery.actionopensystemsettings = 시스템 설정 열기

macos.desktopimportpage.discovery.actionreveal = Finder에서 보기

macos.desktopimportpage.discovery.actionshowagain = 다시 표시

macos.desktopimportpage.discovery.actionswitchrepeat = 반복 확인을 { $folder } 폴더로 전환

macos.desktopimportpage.discovery.actiontryagain = 다시 시도

macos.desktopimportpage.discovery.actionturnoff = 끄기

macos.desktopimportpage.discovery.alldismissed = 이번 확인에서 나온 제안을 모두 무시했습니다.

macos.desktopimportpage.discovery.cancelled = 확인이 취소되었습니다.

macos.desktopimportpage.discovery.checkedheader = { $folder } 폴더 확인함 · { $when }

macos.desktopimportpage.discovery.checkingdetail = 파일 이름과 로컬 ZIP 파일의 파일 목록을 읽고 있습니다.

macos.desktopimportpage.discovery.checkingfolder = { $folder } 폴더 확인 중…

macos.desktopimportpage.discovery.confirmbtnentire = 전체 파일 가져오기

macos.desktopimportpage.discovery.confirmbtnfile = 파일 가져오기

macos.desktopimportpage.discovery.confirmbtnleave = 여기에 두기

macos.desktopimportpage.discovery.confirmbtnpackage = 패키지로 묶어 가져오기

macos.desktopimportpage.discovery.confirmbtnsendentire = 전체 파일 보내기

macos.desktopimportpage.discovery.confirmdestination = 보낼 곳

macos.desktopimportpage.discovery.confirmhealthsized = 가져오기 처리를 위해 { $size } 파일 전체가 내 저널로 전송됩니다. 항목을 추가하기 전에 미리 보고 확인할 수 있도록 내 저널이 파일을 한 시간 동안 보관하며, 실행이 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmhealthunsized = 가져오기 처리를 위해 파일 전체가 내 저널로 전송됩니다. 항목을 추가하기 전에 미리 보고 확인할 수 있도록 내 저널이 파일을 한 시간 동안 보관하며, 실행이 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmmacjournalfolder = 가져오기 처리를 위해 이 mac이 이 폴더에 있는 항목, 사진, 오디오를 내보내기 파일 하나로 묶어 내 저널로 보내며, 필요하면 사진을 변환합니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmmacjournalzipsized = 가져오기 처리를 위해 이 mac이 이 { $size } 파일에 있는 항목, 사진, 오디오를 내보내기 파일 하나로 묶어 내 저널로 보내며, 필요하면 사진을 변환합니다. Apple 일기 내보내기 파일이 아니거나 묶을 수 없으면 아무것도 내 저널로 전송되지 않습니다. 내 저널은 내보내기 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmmacjournalzipunsized = 가져오기 처리를 위해 이 mac이 이 파일에 있는 항목, 사진, 오디오를 내보내기 파일 하나로 묶어 내 저널로 보내며, 필요하면 사진을 변환합니다. Apple 일기 내보내기 파일이 아니거나 묶을 수 없으면 아무것도 내 저널로 전송되지 않습니다. 내 저널은 내보내기 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmmixedbloggersized = 이 가져오기는 Blogger만 가져오지만, 가져오기 처리를 위해 { $size } 파일 전체가 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmmixedbloggerunsized = 이 가져오기는 Blogger만 가져오지만, 가져오기 처리를 위해 파일 전체가 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmmixedgeminisized = 이 가져오기는 Gemini 활동만 가져오지만, 가져오기 처리를 위해 { $size } 파일 전체가 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다. 단, 내 저널에서 Gemini의 원본 보관이 켜져 있으면 삭제하지 않습니다.

macos.desktopimportpage.discovery.confirmmixedgeminiunsized = 이 가져오기는 Gemini 활동만 가져오지만, 가져오기 처리를 위해 파일 전체가 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다. 단, 내 저널에서 Gemini의 원본 보관이 켜져 있으면 삭제하지 않습니다.

macos.desktopimportpage.discovery.confirmmixedkeepbloggersized = 이 가져오기는 Google Keep과 Blogger만 가져오지만, 가져오기 처리를 위해 { $size } 파일 전체가 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmmixedkeepbloggerunsized = 이 가져오기는 Google Keep과 Blogger만 가져오지만, 가져오기 처리를 위해 파일 전체가 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmmixedkeepsized = 이 가져오기는 Google Keep만 가져오지만, 가져오기 처리를 위해 { $size } 파일 전체가 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmmixedkeepunsized = 이 가져오기는 Google Keep만 가져오지만, 가져오기 처리를 위해 파일 전체가 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmregularautoremovesized = 가져오기 처리를 위해 이 { $size } 파일이 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmregularautoremoveunsized = 가져오기 처리를 위해 이 파일이 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmregularkeepablesized = 가져오기 처리를 위해 이 { $size } 파일이 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다. 단, 내 저널에서 이 형식의 원본 보관이 켜져 있으면 삭제하지 않습니다.

macos.desktopimportpage.discovery.confirmregularkeepableunsized = 가져오기 처리를 위해 이 파일이 내 저널로 전송됩니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다. 단, 내 저널에서 이 형식의 원본 보관이 켜져 있으면 삭제하지 않습니다.

macos.desktopimportpage.discovery.confirmwithphotosbloggersized = 가져오기 처리를 위해 Google Photos를 포함한 { $size } 파일 전체가 내 저널로 전송됩니다. 이 가져오기는 Blogger만 가져오고 Google Photos는 가져오지 않습니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmwithphotosbloggerunsized = 가져오기 처리를 위해 Google Photos를 포함한 파일 전체가 내 저널로 전송됩니다. 이 가져오기는 Blogger만 가져오고 Google Photos는 가져오지 않습니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmwithphotoskeepbloggersized = 가져오기 처리를 위해 Google Photos를 포함한 { $size } 파일 전체가 내 저널로 전송됩니다. 이 가져오기는 Google Keep과 Blogger만 가져오고 Google Photos는 가져오지 않습니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmwithphotoskeepbloggerunsized = 가져오기 처리를 위해 Google Photos를 포함한 파일 전체가 내 저널로 전송됩니다. 이 가져오기는 Google Keep과 Blogger만 가져오고 Google Photos는 가져오지 않습니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmwithphotoskeepsized = 가져오기 처리를 위해 Google Photos를 포함한 { $size } 파일 전체가 내 저널로 전송됩니다. 이 가져오기는 Google Keep만 가져오고 Google Photos는 가져오지 않습니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.confirmwithphotoskeepunsized = 가져오기 처리를 위해 Google Photos를 포함한 파일 전체가 내 저널로 전송됩니다. 이 가져오기는 Google Keep만 가져오고 Google Photos는 가져오지 않습니다. 내 저널은 파일을 확인하고, 가져오기가 끝나면 업로드한 사본을 자동으로 삭제합니다.

macos.desktopimportpage.discovery.defermark = 내보내기 파일이 있는지 확인하기 전에 내 저널의 표식을 확인하세요. 그래도 파일은 직접 선택할 수 있습니다.

macos.desktopimportpage.discovery.deferoffline = 지금은 내 저널에 연결할 수 없어, 내 저널이 어떤 내보내기 형식을 지원하는지 이 앱이 확인할 수 없습니다. 파일을 직접 선택하거나 연결된 다음 다시 시도하세요.

macos.desktopimportpage.discovery.deferunpaired = 여기에서 내보내기 파일을 찾으려면 저널을 연결하세요. 지원하는 형식은 내 저널이 이 앱에 알려 줍니다. 그래도 파일은 직접 선택할 수 있습니다.

macos.desktopimportpage.discovery.deferunsupported = 여기에서 지원되는 내보내기 파일을 찾으려면 내 저널을 업데이트하세요. 그래도 파일은 직접 선택할 수 있습니다.

macos.desktopimportpage.discovery.detailsb1 = 선택한 폴더 바로 안에 있는 파일과 압축을 푼 Apple 일기 내보내기 폴더(AppleJournalEntries), 그리고 그 폴더에 있는 로컬 ZIP 파일 안의 파일 목록만 살펴봅니다.

macos.desktopimportpage.discovery.detailsb2 = 항목의 내용을 읽거나, 압축을 풀거나, 파일 이름, 경로 또는 일치 결과를 이 컴퓨터 밖으로 보내는 일은 절대 없습니다.

macos.desktopimportpage.discovery.detailsb3 = 클라우드에만 있는 자리 표시자, 진행 중인 다운로드, 숨겨진 파일, 링크, 암호화되었거나 읽을 수 없는 압축 파일은 건너뜁니다.

macos.desktopimportpage.discovery.detailsb4 = 동기화하는 폴더와는 별개입니다. 확인을 꺼도 그 폴더에는 영향이 없습니다.

macos.desktopimportpage.discovery.detailstoggle = 확인할 때 살펴보는 것

macos.desktopimportpage.discovery.dismissedtoggle = 무시됨({ $count })

macos.desktopimportpage.discovery.emptyclean = { $folder } 폴더에서 지원되는 내보내기 파일을 찾지 못했습니다.

macos.desktopimportpage.discovery.emptypartial = { $folder } 폴더에서 지원되는 내보내기 파일을 찾지 못했지만, 확인하지 못한 항목이 일부 있습니다.

macos.desktopimportpage.discovery.heading = 내보내기 파일 찾기

macos.desktopimportpage.discovery.issueaccess = solstone 앱이 이 항목을 열지 못했습니다. 폴더 권한을 확인하거나 다른 폴더를 선택하세요.

macos.desktopimportpage.discovery.issuechanged = 마지막으로 확인한 뒤 이 항목이 변경되었습니다. 업데이트된 세부 정보를 검토한 다음 다시 선택하세요.

macos.desktopimportpage.discovery.issuefailed = 이 항목의 가져오기를 준비하지 못했습니다. 내 저널로 전송된 것은 없습니다.

macos.desktopimportpage.discovery.issuegone = 그 항목은 더 이상 { $folder } 폴더에 없습니다. 목록을 새로 고치려면 다시 확인하세요.

macos.desktopimportpage.discovery.issueunavailable = 이 가져오기에 사용할 내 저널을 확인하지 못했습니다. 저널 연결을 확인한 다음 다시 시도하세요.

macos.desktopimportpage.discovery.kindblogger = Blogger 내보내기 파일로 보임

macos.desktopimportpage.discovery.kindchat = 채팅 내보내기 파일로 보임

macos.desktopimportpage.discovery.kindenex = Evernote 내보내기 파일로 보임

macos.desktopimportpage.discovery.kindgemini = Gemini 활동 내보내기 파일로 보임

macos.desktopimportpage.discovery.kindhealth = Apple Health 내보내기 파일로 보임

macos.desktopimportpage.discovery.kindjournal = Apple 일기 내보내기 파일로 보임

macos.desktopimportpage.discovery.kindkeep = Google Keep 내보내기 파일로 보임

macos.desktopimportpage.discovery.kindkeepblogger = Google Keep과 Blogger 내보내기 파일로 보임

macos.desktopimportpage.discovery.macjournalpair = 여기에서 폴더와 ZIP을 모두 찾았습니다. 가져올 것 하나를 선택하세요. solstone 앱은 두 항목의 내용이 같은지 알 수 없습니다.

macos.desktopimportpage.discovery.metasized = { $folder } · { $size } · { $date }

macos.desktopimportpage.discovery.metaunsized = { $folder } · { $date }

macos.desktopimportpage.discovery.mixedcaveatgemini = 혼합 ZIP · 이 항목을 선택하면 가져오기 처리를 위해 파일 전체가 내 저널로 전송됩니다. 작업이 끝나면 내 저널이 업로드한 사본을 삭제하지만, Gemini의 원본 보관이 켜져 있으면 삭제하지 않습니다.

macos.desktopimportpage.discovery.mixedcaveatphotosdualblogger = 사진 스캔은 파일 전체를 복사하지 않고 제자리에서 이루어지며, 기억에 남는 사진만 들어옵니다. Blogger를 가져오려면 가져오기 처리를 위해 Google Photos를 포함한 파일 전체가 내 저널로 전송되고, Blogger만 들어옵니다.

macos.desktopimportpage.discovery.mixedcaveatphotosdualkeep = 사진 스캔은 파일 전체를 복사하지 않고 제자리에서 이루어지며, 기억에 남는 사진만 들어옵니다. Google Keep을 가져오려면 가져오기 처리를 위해 Google Photos를 포함한 파일 전체가 내 저널로 전송되고, Google Keep만 들어옵니다.

macos.desktopimportpage.discovery.mixedcaveatphotosdualkeepblogger = 사진 스캔은 파일 전체를 복사하지 않고 제자리에서 이루어지며, 기억에 남는 사진만 들어옵니다. Google Keep과 Blogger를 가져오려면 가져오기 처리를 위해 Google Photos를 포함한 파일 전체가 내 저널로 전송되고, Google Keep과 Blogger만 들어옵니다.

macos.desktopimportpage.discovery.mixedcaveatphotosnotesblogger = 혼합 ZIP · 이 항목을 선택하면 가져오기 처리를 위해 Google Photos를 포함한 파일 전체가 내 저널로 전송됩니다. 이 가져오기는 Blogger만 가져오고 Google Photos는 가져오지 않으며, 작업이 끝나면 내 저널이 업로드한 사본을 삭제합니다.

macos.desktopimportpage.discovery.mixedcaveatphotosnoteskeep = 혼합 ZIP · 이 항목을 선택하면 가져오기 처리를 위해 Google Photos를 포함한 파일 전체가 내 저널로 전송됩니다. 이 가져오기는 Google Keep만 가져오고 Google Photos는 가져오지 않으며, 작업이 끝나면 내 저널이 업로드한 사본을 삭제합니다.

macos.desktopimportpage.discovery.mixedcaveatphotosnoteskeepblogger = 혼합 ZIP · 이 항목을 선택하면 가져오기 처리를 위해 Google Photos를 포함한 파일 전체가 내 저널로 전송됩니다. 이 가져오기는 Google Keep과 Blogger만 가져오고 Google Photos는 가져오지 않으며, 작업이 끝나면 내 저널이 업로드한 사본을 삭제합니다.

macos.desktopimportpage.discovery.mixedcaveattakeout = 혼합 ZIP · 이 항목을 선택하면 가져오기 처리를 위해 파일 전체가 내 저널로 전송됩니다. 작업이 끝나면 내 저널이 업로드한 사본을 삭제합니다.

macos.desktopimportpage.discovery.neverchecked = 아직 확인하지 않음

macos.desktopimportpage.discovery.onetimeaccess = solstone 앱에 { $folder } 폴더에 대한 접근 권한이 없습니다. 시스템 설정 › 개인정보 보호 및 보안 › 파일 및 폴더에서 접근을 허용하거나 다른 폴더를 선택하세요.

macos.desktopimportpage.discovery.onetimecloudbody = 이 컴퓨터의 다른 폴더로 시도하거나, 내보내기 파일을 직접 선택하세요.

macos.desktopimportpage.discovery.onetimecloudheadline = solstone 앱이 { $folder } 폴더를 확인할 수 없습니다

macos.desktopimportpage.discovery.otherheader = 한 번만 확인 · { $folder }

macos.desktopimportpage.discovery.othersubnote = 반복 확인은 { $repeatfolder } 폴더에서 그대로 유지됩니다.

macos.desktopimportpage.discovery.overlaponetime = { $folder } 폴더는 폴더 소스에서도 동기화되고 있습니다. 여기에서 내보내기 파일을 확인하는 것은 별개이며, 폴더 소스의 동기화에는 영향이 없습니다.

macos.desktopimportpage.discovery.overlaprepeat = { $folder } 폴더는 폴더 소스에서도 동기화되고 있습니다. 여기에서 내보내기 파일을 확인하는 것은 별개이며, 이 확인을 꺼도 폴더 소스에서는 계속 동기화됩니다.

macos.desktopimportpage.discovery.oversizechip = 너무 큼

macos.desktopimportpage.discovery.oversizedetailsized = { $size } · 이 파일은 가져오기 한도({ $limit })를 초과합니다. 서비스에서 더 작은 내보내기 파일을 제공한다면 대신 그 파일을 요청하세요.

macos.desktopimportpage.discovery.oversizedetailunsized = 이 파일은 가져오기 한도({ $limit })를 초과합니다. 서비스에서 더 작은 내보내기 파일을 제공한다면 대신 그 파일을 요청하세요.

macos.desktopimportpage.discovery.pausedaccessbody = 이전 제안은 숨겨졌습니다. 확인을 재개하려면 접근 권한을 복원하거나 다른 폴더를 선택하세요.

macos.desktopimportpage.discovery.pausedaccessheadline = 확인 일시 중지됨 · solstone 앱이 { $folder } 폴더에 접근할 수 없습니다

macos.desktopimportpage.discovery.pausedcloudbody = 이 컴퓨터의 다른 폴더로 시도하거나, { $folder } 폴더에서 내보내기 파일을 직접 선택하세요.

macos.desktopimportpage.discovery.pausedcloudheadline = 확인 일시 중지됨 · solstone 앱이 { $folder } 폴더를 확인할 수 없습니다

macos.desktopimportpage.discovery.reasonblogger = ZIP 파일 목록이 Blogger 내보내기 파일과 일치합니다.

macos.desktopimportpage.discovery.reasonchat = ZIP 파일 목록에 conversations.json 파일이 있습니다. ChatGPT인지 Claude인지는 내 저널이 알아냅니다.

macos.desktopimportpage.discovery.reasonenex = .enex 파일입니다.

macos.desktopimportpage.discovery.reasongemini = ZIP 파일 목록이 Gemini 활동 내보내기 파일과 일치합니다.

macos.desktopimportpage.discovery.reasonhealth = ZIP 파일 목록이 Apple Health 내보내기 파일과 일치합니다.

macos.desktopimportpage.discovery.reasonjournalfolder = 폴더 구성이 Apple 일기 내보내기 파일과 일치합니다.

macos.desktopimportpage.discovery.reasonjournalzip = ZIP 파일 목록이 Apple 일기 내보내기 파일과 일치합니다.

macos.desktopimportpage.discovery.reasonkeep = ZIP 파일 목록이 Google Keep 내보내기 파일과 일치합니다.

macos.desktopimportpage.discovery.reasonkeepblogger = ZIP 파일 목록이 Google Keep 및 Blogger와 일치합니다.

macos.desktopimportpage.discovery.reasonmixedblogger = ZIP 파일 목록이 Blogger와 일치하며 다른 파일도 들어 있습니다.

macos.desktopimportpage.discovery.reasonmixedgemini = ZIP 파일 목록이 Gemini 활동과 일치하며 다른 파일도 들어 있습니다.

macos.desktopimportpage.discovery.reasonmixedkeep = ZIP 파일 목록이 Google Keep과 일치하며 다른 파일도 들어 있습니다.

macos.desktopimportpage.discovery.reasonmixedkeepblogger = ZIP 파일 목록이 Google Keep 및 Blogger와 일치하며 다른 파일도 들어 있습니다.

macos.desktopimportpage.discovery.reasonphotosblogger = ZIP 파일 목록이 Google Photos 및 Blogger와 일치합니다.

macos.desktopimportpage.discovery.reasonphotoskeep = ZIP 파일 목록이 Google Photos 및 Google Keep과 일치합니다.

macos.desktopimportpage.discovery.reasonphotoskeepblogger = ZIP 파일 목록이 Google Photos, Google Keep 및 Blogger와 일치합니다.

macos.desktopimportpage.discovery.repeatactiveidle = { $folder } 폴더 자동 확인 중

macos.desktopimportpage.discovery.repeatmeta = 마지막 확인: { $when }

macos.desktopimportpage.discovery.repeatmetapartial = 마지막 확인: { $when } · 일부 항목 건너뜀

macos.desktopimportpage.discovery.repeatoptinempty = 요청한 내보내기 파일이 아직 도착하지 않았다면, solstone 앱이 { $folder } 폴더를 다시 확인할 수 있습니다. 앱이 시작될 때, 이 mac이 깨어날 때, 가져오기를 열 때, 그리고 앱이 실행되는 동안 약 15분마다 확인합니다. 반복 확인은 이곳에 있는 로컬 ZIP 파일과 압축을 푼 Apple 일기 내보내기 폴더 안의 파일 목록도 살펴보며, 새 내보내기 파일이 도착하면 가져오기에 개수를 표시합니다.

macos.desktopimportpage.discovery.repeatoptinenable = { $folder } 폴더 계속 확인

macos.desktopimportpage.discovery.repeatoptinheading = { $folder } 폴더를 계속 확인하시겠습니까?

macos.desktopimportpage.discovery.repeatoptinmatches = solstone 앱이 { $folder } 폴더를 다시 확인할 수 있습니다. 앱이 시작될 때, 이 mac이 깨어날 때, 가져오기를 열 때, 그리고 앱이 실행되는 동안 약 15분마다 확인합니다. 반복 확인은 이곳에 있는 로컬 ZIP 파일과 압축을 푼 Apple 일기 내보내기 폴더 안의 파일 목록도 살펴봅니다. 이번 확인의 결과는 그대로 유지되며, 나중에 도착하는 새 내보내기 파일만 가져오기에 개수로 표시됩니다.

macos.desktopimportpage.discovery.repeatoptinnotnow = 지금 안 함

macos.desktopimportpage.discovery.scopedefault = { $folder } 폴더에 내 저널이 가져올 수 있는 내보내기 파일이 있는지 확인하세요. 확인할 때는 그 폴더의 파일 이름, 그리고 로컬 ZIP 파일과 압축을 푼 Apple 일기 내보내기 폴더 안의 파일 목록을 읽으며, 관련 없는 ZIP 파일도 포함됩니다. 항목의 내용은 열지 않으며, 항목을 선택할 때까지 아무것도 내 저널로 전송되지 않습니다.

macos.desktopimportpage.discovery.scopemanual = 내 저널이 가져올 수 있는 내보내기 파일이 있는지 확인할 로컬 폴더를 선택하세요. 확인할 때는 그 폴더의 파일 이름, 그리고 로컬 ZIP 파일과 압축을 푼 Apple 일기 내보내기 폴더 안의 파일 목록을 읽으며, 관련 없는 ZIP 파일도 포함됩니다. 항목의 내용은 열지 않으며, 항목을 선택할 때까지 아무것도 내 저널로 전송되지 않습니다.

macos.desktopimportpage.discovery.skippedbody = solstone 앱은 아무것도 저절로 다운로드되지 않도록 클라우드 자리 표시자를 건너뜁니다. 진행 중인 다운로드, 링크, 숨겨진 항목, 암호화되었거나 읽을 수 없는 ZIP 파일, 목록 한도를 넘는 압축 파일도 건너뛰며, 매우 큰 폴더에서 확인 한도에 도달하면 나머지 항목도 건너뜁니다.

macos.desktopimportpage.discovery.skippedcounted.plural = { $count ->
   *[other] { $folder } 폴더에서 확인하지 못한 항목 { $count }개를 건너뛰었습니다.
}

macos.desktopimportpage.discovery.skippedlimit = { $folder } 폴더의 일부 항목을 확인하지 못했습니다.

macos.desktopimportpage.discovery.skippedtoggle = 일부 항목을 건너뛴 이유

macos.desktopimportpage.discovery.splitgap.plural = { $count ->
   *[other] 분할 파일 { $missing }번이 여기에 없으며, 전체 분할 파일 수는 알 수 없습니다. solstone 앱은 분할 파일을 자동으로 합치지 않습니다.
}

macos.desktopimportpage.discovery.splitguidance = 문제없이 가져오려면 원하는 제품만 포함한 더 작은 Google 테이크아웃 내보내기를 요청하세요.

macos.desktopimportpage.discovery.splitheading.plural = { $count ->
   *[other] 분할된 내보내기 파일로 보임 · 분할 파일 { $count }개 찾음
}

macos.desktopimportpage.discovery.splitunknown.plural = { $count ->
   *[other] 분할 파일 { $parts }번만 여기에 있으며, 전체 분할 파일 수는 알 수 없습니다. solstone 앱은 분할 파일을 자동으로 합치지 않습니다.
}

macos.desktopimportpage.discovery.stopped = { $folder } 폴더 확인을 중지하고, 저장된 제안과 무시한 기록을 지웠습니다. 이미 선택한 가져오기에는 영향이 없습니다.

macos.desktopimportpage.discovery.stoppedmacnote = solstone 앱에서 이 폴더 정보가 지워지며, 시스템 설정의 파일 및 폴더 항목은 변경되지 않습니다.

macos.desktopimportpage.discovery.switchbody = { $oldfolder } 폴더 확인이 중지되고, 저장된 무시 기록이 지워집니다. 이미 선택한 가져오기에는 영향이 없습니다.

macos.desktopimportpage.discovery.switchconfirm = 폴더 전환

macos.desktopimportpage.discovery.switchheading = 반복 확인을 { $newfolder } 폴더로 전환하시겠습니까?

macos.desktopimportpage.discovery.switchkeep = { $oldfolder } 폴더 유지

macos.desktopimportpage.discovery.xdghome = 이 컴퓨터에 별도의 다운로드 폴더가 설정되어 있지 않습니다. solstone 앱은 홈 폴더 전체를 확인하지 않습니다. 대신 특정 폴더를 선택하세요.

macos.desktopimportpage.expired = 만료됨

macos.desktopimportpage.files = 파일

macos.desktopimportpage.import = 가져오기

macos.desktopimportpage.importsneedyou = 가져오기 확인 필요

macos.desktopimportpage.importswaitonthisdeviceuntilyouconnectajourna = 가져오기 항목은 저널을 연결할 때까지 이 기기에서 대기합니다.

macos.desktopimportpage.importswaituntilyouconfirmyourjournalsmark = 가져오기 항목은 내 저널의 표식을 확인할 때까지 대기합니다.

macos.desktopimportpage.importswaituntilyourjournalisupdated = 가져오기 항목은 내 저널이 업데이트될 때까지 대기합니다.

macos.desktopimportpage.insufficientspace = 내 저널이 있는 곳에 이 { $total } 파일을 저장할 공간이 부족합니다. 그곳의 공간을 확보하거나 완료되지 않은 가져오기를 취소한 다음 다시 시도하세요.

macos.desktopimportpage.integritymismatch = 파일이 온전하게 도착하지 않았습니다. 다시 보내세요.

macos.desktopimportpage.inyourjournal = 내 저널에 도착했습니다.

macos.desktopimportpage.inyourjournalrelative = 내 저널에 도착함 · { $relative }

macos.desktopimportpage.itsalreadygonefromthisdevice = 이미 이 기기에 없습니다.

macos.desktopimportpage.itsalreadyinyourjournal = 이미 내 저널에 있습니다.

macos.desktopimportpage.itslargerthanyourjournaltakes = 내 저널이 받을 수 있는 크기보다 큽니다

macos.desktopimportpage.itssendingnowsonothingchanged = 지금 보내는 중이라 변경된 것이 없습니다.

macos.desktopimportpage.journalreview.days.plural = { $count ->
   *[other] { $count }일
}

macos.desktopimportpage.journalreview.detail = 내 저널에서 검토를 기다리고 있습니다.

macos.desktopimportpage.journalreview.summary = { $days } · { $thoughts }

macos.desktopimportpage.journalreview.thoughts.plural = { $count ->
   *[other] 생각 { $count }개
}

macos.desktopimportpage.moreimports = 가져오기 더 보기

macos.desktopimportpage.moreimportssubline = 내 저널의 가이드, 옵션, 가져오기 기록

macos.desktopimportpage.notgoingtoyourjournalrightnoweachonesayswhy = 지금은 내 저널에 들어가지 않고 있습니다. 각 항목에 이유가 표시됩니다.

macos.desktopimportpage.nothingchangeditmayhavemovedoncheckthelist = 변경된 것이 없습니다. 이미 다음 단계로 넘어갔을 수 있으니 목록을 확인하세요.

macos.desktopimportpage.nothingwassavedonthisdevice = 이 기기에 아무것도 저장되지 않았습니다.

macos.desktopimportpage.nothingyet = 아직 없습니다.

macos.desktopimportpage.openimporttoreview = 가져오기를 열어 검토하고 시작하세요.

macos.desktopimportpage.openimporttoseewhy = 이유를 보려면 가져오기를 여세요.

macos.desktopimportpage.openscreenshots = 스크린샷 열기

macos.desktopimportpage.paused = 일시 중지됨

macos.desktopimportpage.pauseddetail = { $total } 중 { $sent }에서 일시 중지되었습니다. 계속할 수 있게 되면 여기서부터 이어집니다.

macos.desktopimportpage.pausedsubline = { $total } 중 { $sent }에서 일시 중지됨

macos.desktopimportpage.pillready.plural = { $count ->
   *[other] { $count }건 검토할 준비가 됨
}

macos.desktopimportpage.progressbytes = { $total } 중 { $sent }({ $percent }%)

macos.desktopimportpage.readytoreview = 검토할 준비가 됨

macos.desktopimportpage.recent = 최근 항목

macos.desktopimportpage.recentcomplete = 가져오기 완료 · { $relative }

macos.desktopimportpage.recentcompletea11y = { $name }, 가져오기 완료, { $relative }. 내 저널에서 열기.

macos.desktopimportpage.recentcompleteplaina11y = { $name }, 가져오기 완료, { $relative }.

macos.desktopimportpage.recentfailed = 가져오기 실패 · { $relative }

macos.desktopimportpage.recentfaileda11y = { $name }, 가져오기 실패, { $relative }. 내 저널에서 열기.

macos.desktopimportpage.recentfailedplaina11y = { $name }, 가져오기 실패, { $relative }.

macos.desktopimportpage.recentrowa11y = { $name }, 내 저널에 도착함, { $relative }. 내 저널에서 열기.

macos.desktopimportpage.recentrowplaina11y = { $name }, 내 저널에 도착함, { $relative }.

macos.desktopimportpage.remove = 삭제

macos.desktopimportpage.remove2 = { $value0 } 항목을{ $slot0 }삭제하시겠습니까?

macos.desktopimportpage.resumingfrom = { $total } 중 { $sent }부터 재개하는 중

macos.desktopimportpage.reviewdetail = 내 저널에 저장되었습니다. 시작하려면 미리 보고 확인하세요.

macos.desktopimportpage.reviewdetailhour = 내 저널에 저장되었습니다. 내 저널이 대기 중인 사본을 삭제하기 전에 한 시간 안에 검토하세요.

macos.desktopimportpage.reviewexpired = 내 저널에 대기 중이던 사본이 만료되었습니다. 파일은 여전히 이 기기에 있습니다.

macos.desktopimportpage.reviewinyourjournal = 내 저널에서 검토

macos.desktopimportpage.reviewiteminyourjournal = 내 저널에서 { $name } 검토

macos.desktopimportpage.savedonthisdevice = 이 기기에 저장됨:{ $slot0 }{ $value0 }

macos.desktopimportpage.savingonthisdeviceof = 이 기기에 저장 중:{ $slot0 }{ $value1 }{ $slot1 }중{ $slot2 }{ $value0 }

macos.desktopimportpage.screenshotscomeinontheirown = 직접 찍는 스크린샷

macos.desktopimportpage.sendagaintoreview = 검토 목록으로 다시 보내기

macos.desktopimportpage.sending = 보내는 중

macos.desktopimportpage.sendingtoyourjournal = 내 저널로 보내는 중…

macos.desktopimportpage.senditemagaintoreview = { $name } 항목을 검토 목록으로 다시 보내기

macos.desktopimportpage.setupscreenshots = 스크린샷 설정

macos.desktopimportpage.somethingyouwereaddingdidntfinishsavingaddita = 추가하던 항목이 끝까지 저장되지 않았습니다. 다시 추가하세요.

macos.desktopimportpage.stateannouncement = { $name }, { $state }

macos.desktopimportpage.statusreadyheadline.plural = { $count ->
   *[other] 가져오기 { $count }건 검토할 준비가 됨
}

macos.desktopimportpage.takeoutphotos.action.addmissingparts = 빠진 분할 파일 추가…

macos.desktopimportpage.takeoutphotos.action.addmoreparts = 분할 파일 더 추가…

macos.desktopimportpage.takeoutphotos.action.cancel = 취소

macos.desktopimportpage.takeoutphotos.action.cancelimport = 가져오기 취소

macos.desktopimportpage.takeoutphotos.action.cancelscan = 스캔 취소

macos.desktopimportpage.takeoutphotos.action.chooseanotherexport = 다른 내보내기 파일 선택…

macos.desktopimportpage.takeoutphotos.action.chooseanotherfolder = 다른 폴더 선택…

macos.desktopimportpage.takeoutphotos.action.choosearchives = 분할 압축 파일 선택…

macos.desktopimportpage.takeoutphotos.action.chooseexport = 내보내기 파일 선택…

macos.desktopimportpage.takeoutphotos.action.chooseexporttoresume = 재개할 내보내기 파일 선택…

macos.desktopimportpage.takeoutphotos.action.choosefolder = 압축을 푼 폴더 선택…

macos.desktopimportpage.takeoutphotos.action.close = 닫기

macos.desktopimportpage.takeoutphotos.action.dismiss = 닫기

macos.desktopimportpage.takeoutphotos.action.done = 완료

macos.desktopimportpage.takeoutphotos.action.locateexport = 내보내기 파일 찾기…

macos.desktopimportpage.takeoutphotos.action.openreview = 내 저널에서 검토

macos.desktopimportpage.takeoutphotos.action.openupdates = 업데이트 열기

macos.desktopimportpage.takeoutphotos.action.remove = 제거

macos.desktopimportpage.takeoutphotos.action.removea11y = 선택 항목에서 { $name } 제거

macos.desktopimportpage.takeoutphotos.action.rescantoresume = 다시 스캔하여 재개

macos.desktopimportpage.takeoutphotos.action.scanagain = 다시 스캔

macos.desktopimportpage.takeoutphotos.action.scanexport = 내보내기 파일 스캔

macos.desktopimportpage.takeoutphotos.action.startfreshscan = 새 스캔 시작

macos.desktopimportpage.takeoutphotos.action.stophere = 여기서 중지

macos.desktopimportpage.takeoutphotos.action.tryagain = 다시 시도

macos.desktopimportpage.takeoutphotos.action.viewinjournal = 내 저널에서 보기

macos.desktopimportpage.takeoutphotos.availability.featuredisabled = 이 빌드에서는 Google 테이크아웃 사진 스캔이 아직 준비되지 않았습니다. 내보내기 파일은 원래 위치에 그대로 있으며 복사되지 않습니다.

macos.desktopimportpage.takeoutphotos.availability.markunconfirmed = Google 테이크아웃 내보내기 파일을 스캔하기 전에 내 저널의 표식을 확인하세요. 확인할 때까지 아무것도 내 저널로 전송되지 않습니다.

macos.desktopimportpage.takeoutphotos.availability.offline = 지금은 내 저널에 연결할 수 없습니다. 기억에 남는 사진 중 무엇을 가져올지 선택하려면 solstone 앱에 내 저널이 필요합니다. 연결된 다음 다시 시도하세요.

macos.desktopimportpage.takeoutphotos.availability.serviceunavailable = 지금은 Google 테이크아웃 사진 스캔을 사용할 수 없습니다. 내보내기 파일은 원래 위치에 그대로 있으며 복사되지 않습니다.

macos.desktopimportpage.takeoutphotos.availability.unpaired = Google 테이크아웃 사진을 가져오려면 저널을 연결하세요. 기억에 남는 사진 중 무엇을 가져올지는 내 저널이 선택합니다.

macos.desktopimportpage.takeoutphotos.cancelconfirm.heading = 사진 가져오기를 중지하시겠습니까?

macos.desktopimportpage.takeoutphotos.cancelconfirm.keepgoing = 계속 진행

macos.desktopimportpage.takeoutphotos.cancelconfirm.matched = { $count ->
   *[other] 사진 { $display }장은 이미 내 저널에 있는 사진과 일치하여 연결된 상태로 유지됩니다.
}

macos.desktopimportpage.takeoutphotos.cancelconfirm.received = { $count ->
   *[other] 사진 { $display }장은 이미 내 저널에 도착했으며 그대로 유지됩니다. 내 저널에서 이 가져오기를 검토하거나 사진을 개별적으로 삭제할 수 있습니다.
}

macos.desktopimportpage.takeoutphotos.cancelconfirm.remaining = { $count ->
   *[other] 남은 사진 { $display }장은 가져오지 않습니다.
}

macos.desktopimportpage.takeoutphotos.cancelconfirm.stop = 사진 가져오기 중지

macos.desktopimportpage.takeoutphotos.cancelconfirm.untouched = 내보내기 파일은 그대로 유지됩니다.

macos.desktopimportpage.takeoutphotos.cancelled.bodynone = 내 저널에 아무것도 추가되지 않았습니다. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.cancelled.heading = 가져오기 취소됨

macos.desktopimportpage.takeoutphotos.cancelled.nomore = 사진이 더 들어오지 않습니다. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.cancelled.received = { $count ->
   *[other] 이미 도착한 사진 { $display }장은 내 저널에 남습니다.
}

macos.desktopimportpage.takeoutphotos.cancelled.stoppedheading = 가져오기 중지됨

macos.desktopimportpage.takeoutphotos.completed.availability = { $count ->
   *[other] 내 저널이 보관하는 사진은 내 저널이 설명을 마치면 해당 날짜에 표시됩니다.
}

macos.desktopimportpage.takeoutphotos.completed.localdups = { $count ->
   *[other] 이 내보내기 파일 안의 중복 사본 { $display }개를 로컬에서 하나로 합쳤습니다.
}

macos.desktopimportpage.takeoutphotos.completed.maincopyplain = 내보내기 파일은 기본 사본으로 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.completed.maincopyreceived = 내보내기 파일은 기본 사본으로 원래 위치에 그대로 있습니다. 내 저널에서 이 가져오기를 검토하거나 사진을 개별적으로 삭제할 수 있습니다.

macos.desktopimportpage.takeoutphotos.completed.matched.allbody = { $count ->
   *[other] 선택된 사진 { $display }장 모두 이미 내 저널에 있는 사진과 일치하여, 사본을 더 추가하지 않고 연결했습니다.
}

macos.desktopimportpage.takeoutphotos.completed.matched.heading = Google 테이크아웃 사진이 일치했습니다

macos.desktopimportpage.takeoutphotos.completed.matched.partialbody = { $count ->
   *[other] 선택된 사진 { $display }장은 이미 내 저널에 있는 사진과 일치하여, 사본을 더 추가하지 않고 연결했습니다.
}

macos.desktopimportpage.takeoutphotos.completed.otherleftout = { $count ->
   *[other] 선택된 다른 사진 { $display }장은 이전에 내 저널에서 제외되어 이번에도 들어오지 않았습니다.
}

macos.desktopimportpage.takeoutphotos.completed.othermatched = { $count ->
   *[other] 선택된 다른 사진 { $display }장은 이미 내 저널에 있는 사진과 일치하여, 사본을 더 추가하지 않고 연결했습니다.
}

macos.desktopimportpage.takeoutphotos.completed.othersuppressed = { $count ->
   *[other] 선택된 다른 사진 { $display }장은 이전에 내 저널에서 제거되어 이번에도 들어오지 않았습니다.
}

macos.desktopimportpage.takeoutphotos.completed.received.heading = Google 테이크아웃 사진을 받았습니다

macos.desktopimportpage.takeoutphotos.completed.received.plain = { $count ->
   *[other] 사진 { $display }장이 내 저널에 도착했습니다.
}

macos.desktopimportpage.takeoutphotos.completed.received.single = { $count ->
   *[other] 사진 { $display }장이 내 저널에 도착했습니다({ $date }).
}

macos.desktopimportpage.takeoutphotos.completed.received.span = 사진 { $display }장이 내 저널에 도착했습니다({ $earliest }~{ $latest }).

macos.desktopimportpage.takeoutphotos.completed.stayedout.allleftout = { $count ->
   *[other] 선택된 사진 { $display }장 모두 이전에 내 저널에서 제외되어 이번에도 들어오지 않았습니다.
}

macos.desktopimportpage.takeoutphotos.completed.stayedout.allsuppressed = { $count ->
   *[other] 선택된 사진 { $display }장 모두 이전에 내 저널에서 제거되어 이번에도 들어오지 않았습니다.
}

macos.desktopimportpage.takeoutphotos.completed.stayedout.heading = 추가된 새 사진 없음

macos.desktopimportpage.takeoutphotos.destination = 보낼 곳

macos.desktopimportpage.takeoutphotos.details.leftoutreceipt = { $count ->
   *[other] 이전에 내 저널에서 제외된 사진 { $display }장(들어오지 않음)
}

macos.desktopimportpage.takeoutphotos.details.linked = { $count ->
   *[other] 이미 내 저널에 있는 사진과 일치한 사진 { $display }장(연결됨)
}

macos.desktopimportpage.takeoutphotos.details.localdups = { $count ->
   *[other] 내보내기 파일에서 하나로 합친 중복 사본 { $display }개
}

macos.desktopimportpage.takeoutphotos.details.otherleftout = { $count ->
   *[other] 제외된 다른 항목 { $display }개
}

macos.desktopimportpage.takeoutphotos.details.summary = 가져오기 세부 정보

macos.desktopimportpage.takeoutphotos.details.suppressed = { $count ->
   *[other] 이전에 내 저널에서 제거된 사진 { $display }장(들어오지 않음)
}

macos.desktopimportpage.takeoutphotos.details.unreadable = { $count ->
   *[other] 읽을 수 없는 항목 { $display }개 건너뜀
}

macos.desktopimportpage.takeoutphotos.details.unsupported = { $count ->
   *[other] 지원되지 않는 형식의 사진 { $display }장 건너뜀
}

macos.desktopimportpage.takeoutphotos.discovery.a11y.scanphotos = { $name }의 사진 검토 및 스캔

macos.desktopimportpage.takeoutphotos.discovery.action.scanphotos = 사진 스캔…

macos.desktopimportpage.takeoutphotos.discovery.guarantee = 제자리에서 스캔합니다. 압축 파일 전체는 복사되지 않고 기억에 남는 사진만 들어오며, 내보내기 파일은 계속 기본 사본으로 남습니다.

macos.desktopimportpage.takeoutphotos.discovery.kindphotos = Google Photos 내보내기 파일로 보임

macos.desktopimportpage.takeoutphotos.discovery.kindphotosmixedexport = Google Photos 내보내기 파일로 보임 · 혼합 내보내기 파일

macos.desktopimportpage.takeoutphotos.discovery.kindphotosmixedzip = Google Photos 내보내기 파일로 보임 · 혼합 ZIP

macos.desktopimportpage.takeoutphotos.discovery.mixedcaveat = 이 내보내기 파일에 있는 다른 Google 테이크아웃 제품은 여기에서 가져오지 않습니다. 지원되는 다른 Google 테이크아웃 제품을 가져오려면 Google Photos를 뺀 별도의 내보내기를 요청하세요.

macos.desktopimportpage.takeoutphotos.discovery.reasonphotos = ZIP 파일 목록이 Google Photos와 일치합니다.

macos.desktopimportpage.takeoutphotos.discovery.reasonphotosgroup = { $count ->
   *[other] 분할 파일 { $display }개의 ZIP 파일 목록이 Google Photos와 일치합니다.
}

macos.desktopimportpage.takeoutphotos.empty.noeligible.body = solstone 앱이 이 내보내기 파일에서 확인 조건에 맞는 JPEG 또는 PNG 사진을 찾지 못했습니다. 내보내기 파일은 그대로 유지됩니다.

macos.desktopimportpage.takeoutphotos.empty.noeligible.heading = 확인 조건에 맞는 사진 없음

macos.desktopimportpage.takeoutphotos.empty.nomemorable.body = { $count ->
   *[other] 확인한 사진 { $display }장 중에 기억에 남는 사진이 없었습니다. 내보내기 파일은 그대로 유지됩니다.
}

macos.desktopimportpage.takeoutphotos.empty.nomemorable.heading = 가져올 기억에 남는 사진 없음

macos.desktopimportpage.takeoutphotos.empty.nophotos.body = solstone 앱이 이 내보내기 파일에서 확인할 사진 파일을 찾지 못했습니다. 내보내기 파일은 그대로 유지됩니다.

macos.desktopimportpage.takeoutphotos.empty.nophotos.heading = 확인할 사진을 찾을 수 없음

macos.desktopimportpage.takeoutphotos.failed.archive.body = 분할 압축 파일이 하나 이상 손상되었거나 불완전해 보입니다. 해당 분할 파일을 다시 다운로드하거나 Google 테이크아웃에서 새 내보내기를 요청한 다음 다시 시도하세요. 복사된 것은 없습니다.

macos.desktopimportpage.takeoutphotos.failed.archive.bodypartial = 분할 압축 파일이 하나 이상 손상되었거나 불완전해 보입니다. 해당 분할 파일을 다시 다운로드하거나 Google 테이크아웃에서 새 내보내기를 요청한 다음, 다시 스캔하여 남은 사진을 가져오세요. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.failed.archive.heading = 이 압축 파일을 읽지 못했습니다

macos.desktopimportpage.takeoutphotos.failed.encrypted.body = solstone 앱은 비밀번호로 보호된 압축 파일을 스캔할 수 없습니다. 먼저 압축을 푼 다음 대신 그 폴더를 선택하세요. 복사된 것은 없습니다.

macos.desktopimportpage.takeoutphotos.failed.encrypted.heading = 암호화된 압축 파일을 읽지 못했습니다

macos.desktopimportpage.takeoutphotos.failed.folder.body = solstone 앱이 이 폴더를 끝까지 읽지 못했습니다. 바로 가기, 별칭, 클라우드에만 있는 자리 표시자 없이 읽을 수 있는 로컬 파일만 들어 있는지 확인한 다음 다시 시도하세요. 복사된 것은 없습니다.

macos.desktopimportpage.takeoutphotos.failed.folder.bodypartial = solstone 앱이 이 폴더를 끝까지 읽지 못했습니다. 바로 가기, 별칭, 클라우드에만 있는 자리 표시자 없이 읽을 수 있는 로컬 파일만 들어 있는지 확인한 다음, 다시 스캔하여 남은 사진을 가져오세요. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.failed.folder.heading = 이 내보내기 폴더를 읽지 못했습니다

macos.desktopimportpage.takeoutphotos.failed.generic.body = 가져오기가 끝나기 전에 문제가 발생했습니다. 내보내기 파일은 원래 위치에 그대로 있으며 복사되지 않습니다.

macos.desktopimportpage.takeoutphotos.failed.generic.bodymsg = { $errorMessage } 내보내기 파일은 원래 위치에 그대로 있으며 복사되지 않습니다.

macos.desktopimportpage.takeoutphotos.failed.generic.bodypartial = 가져오기가 끝나기 전에 문제가 발생했습니다. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.failed.generic.bodypartialmsg = { $errorMessage } 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.failed.generic.heading = Google 테이크아웃 사진 가져오기를 완료하지 못했습니다

macos.desktopimportpage.takeoutphotos.failed.limit.body = 이 내보내기는 파일이나 데이터가 너무 많아 제자리에서 한 번에 가져올 수 없습니다. 번호가 붙은 분할 파일을 빼지 말고, Google 테이크아웃에서 범위를 좁힌 온전한 내보내기를 요청하세요. 복사된 것은 없습니다.

macos.desktopimportpage.takeoutphotos.failed.limit.bodypartial = 이 내보내기는 제자리에서 한 번에 가져올 수 있는 한도를 초과했습니다. 번호가 붙은 분할 파일을 빼지 말고, Google 테이크아웃에서 범위를 좁힌 온전한 내보내기를 요청하세요. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.failed.limit.heading = 내보내기 파일이 너무 커서 한 번에 가져올 수 없습니다

macos.desktopimportpage.takeoutphotos.failed.limittgz.body = 이 TGZ 내보내기 파일은 TGZ 가져오기 한도를 초과했습니다. 먼저 압축을 풀고 그 폴더를 선택하거나, Google 테이크아웃에서 ZIP 또는 범위를 좁힌 온전한 내보내기를 요청하세요. 복사된 것은 없습니다.

macos.desktopimportpage.takeoutphotos.failed.limittgz.bodypartial = 이 TGZ 내보내기 파일은 TGZ 가져오기 한도를 초과했습니다. 남은 사진을 가져오려면 먼저 압축을 풀고 그 폴더를 선택하거나, Google 테이크아웃에서 ZIP 또는 범위를 좁힌 온전한 내보내기를 요청하세요. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.failed.limittgz.heading = 내보내기 파일이 너무 커서 TGZ로 가져올 수 없습니다

macos.desktopimportpage.takeoutphotos.failed.space.body = 내 저널이 있는 곳의 공간을 확보한 다음 다시 시작하세요. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.failed.space.bodypartial = 내 저널이 있는 곳의 공간을 확보한 다음, 변경하지 않은 내보내기 파일을 다시 스캔하여 나머지를 가져오세요. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.failed.space.heading = 내 저널을 위한 공간이 부족합니다

macos.desktopimportpage.takeoutphotos.heading = Google 테이크아웃 사진

macos.desktopimportpage.takeoutphotos.how.b1 = solstone 앱은 ZIP 또는 TGZ 분할 파일이나 압축을 푼 내보내기 폴더에서 사진의 날짜, 위치, 즐겨찾기 여부, 그리고 스크린샷인지, 공유된 것인지, 휴지통에 있는지를 로컬에서 읽습니다.

macos.desktopimportpage.takeoutphotos.how.b2 = 내 저널은 그 세부 정보만으로 기억에 남는 사진 중 어떤 사진이 내 하루하루에 어울리는지 선택합니다. 파일 경로, 파일 이름, 앨범 이름, 인물 목록은 이 mac에 남아 있습니다.

macos.desktopimportpage.takeoutphotos.how.b3 = 확인하기 전에는 어떤 사진 이미지도 내 저널에 들어가지 않으며, 확인한 뒤에도 선택된 사진의 작은 사본만 들어옵니다.

macos.desktopimportpage.takeoutphotos.how.b4 = 공유된 사진은 즐겨찾기로 표시한 것이 아니면 제외됩니다.

macos.desktopimportpage.takeoutphotos.how.b5 = 이 버전은 JPEG 및 PNG 사진을 읽습니다. 동영상은 건너뛰며, HEIC 같은 다른 사진 형식은 건너뛰고 개수를 셉니다.

macos.desktopimportpage.takeoutphotos.how.b6 = TGZ 압축 파일은 확인한 뒤 선택된 사진을 위해 로컬에서 한 번 더 읽어야 합니다.

macos.desktopimportpage.takeoutphotos.how.b7 = 클라우드에만 있는 자리 표시자는 다운로드하지 않으며, 이 기능이 Google에 로그인하거나 저절로 내보내기 파일을 계속 확인하는 일은 절대 없습니다.

macos.desktopimportpage.takeoutphotos.how.trigger = 스캔 방식

macos.desktopimportpage.takeoutphotos.interrupted.changedheading = 일시 중지됨 · 내보내기 파일 변경됨

macos.desktopimportpage.takeoutphotos.interrupted.changedscanbody = 스캔하는 동안 내보내기 파일이 변경되었으므로 새 스캔을 시작하세요. 내 저널에 들어간 것은 없습니다.

macos.desktopimportpage.takeoutphotos.interrupted.changedtransferbody = 스캔한 뒤 내보내기 파일이 변경되었으므로, 남은 사진을 가져오려면 새 스캔을 시작하세요.

macos.desktopimportpage.takeoutphotos.interrupted.errorbodyinplace = 이 가져오기가 끝나기 전에 중단되었습니다. 남은 사진을 가져오려면 변경하지 않은 내보내기 파일을 다시 스캔하고 다시 확인하세요.

macos.desktopimportpage.takeoutphotos.interrupted.errorbodyinplacemsg = { $errorMessage } 남은 사진을 가져오려면 변경하지 않은 내보내기 파일을 다시 스캔하고 다시 확인하세요.

macos.desktopimportpage.takeoutphotos.interrupted.errorbodyrechoose = 이 가져오기가 끝나기 전에 중단되었습니다. 변경하지 않은 내보내기 파일을 다시 선택하여 다시 스캔하고, 남은 사진 가져오기를 확인하세요.

macos.desktopimportpage.takeoutphotos.interrupted.errorbodyrechoosemsg = { $errorMessage } 변경하지 않은 내보내기 파일을 다시 선택하여 다시 스캔하고, 남은 사진 가져오기를 확인하세요.

macos.desktopimportpage.takeoutphotos.interrupted.missingbody = 드라이브를 다시 연결하거나 변경하지 않은 내보내기 파일을 찾아, 다시 스캔하고 나머지 가져오기를 마치세요.

macos.desktopimportpage.takeoutphotos.interrupted.missingheading = 재개하지 못함 · 내보내기 파일을 찾을 수 없음

macos.desktopimportpage.takeoutphotos.interrupted.offlineautobody = 이 실행이 만료되기 전에 내 저널이 다시 연결되면 자동으로 재개됩니다. 그렇지 않으면 변경하지 않은 내보내기 파일을 다시 스캔하여 마칠 수 있습니다.

macos.desktopimportpage.takeoutphotos.interrupted.offlineautoheading = 일시 중지됨 · 내 저널을 기다리는 중

macos.desktopimportpage.takeoutphotos.interrupted.offlinemanualheading = 일시 중지됨 · 내 저널에 연결할 수 없음

macos.desktopimportpage.takeoutphotos.interrupted.offlinemanualinplacebody = 내 저널에 연결할 수 없었습니다. 다시 연결되면 변경하지 않은 내보내기 파일을 다시 스캔하고 다시 확인하여 남은 사진을 가져오세요.

macos.desktopimportpage.takeoutphotos.interrupted.offlinemanualrechoosebody = 내 저널에 연결할 수 없었습니다. 다시 연결되면 변경하지 않은 내보내기 파일을 다시 선택하여 다시 스캔하고, 남은 사진 가져오기를 확인하세요.

macos.desktopimportpage.takeoutphotos.interrupted.restartbodyinplace = { $count ->
   *[other] 가져올 사진이 { $display }장 남았습니다. 변경하지 않은 내보내기 파일을 다시 스캔하고 다시 확인하여 마저 가져오세요.
}

macos.desktopimportpage.takeoutphotos.interrupted.restartbodyrechoose = { $count ->
   *[other] 가져올 사진이 { $display }장 남았습니다. 변경하지 않은 내보내기 파일을 다시 선택하여 다시 스캔하고, 남은 사진 가져오기를 확인하세요.
}

macos.desktopimportpage.takeoutphotos.interrupted.restartbodyunknown = 이전 가져오기가 완료되지 않았습니다. 변경하지 않은 내보내기 파일을 다시 선택하여 다시 스캔하고, 남은 사진 가져오기를 확인하세요.

macos.desktopimportpage.takeoutphotos.interrupted.restartheadingcounts = { $count ->
   *[other] 선택된 사진 { $totalDisplay }장 중 { $doneDisplay }장에서 가져오기 일시 중지됨
}

macos.desktopimportpage.takeoutphotos.interrupted.restartheadingplain = 가져오기 일시 중지됨

macos.desktopimportpage.takeoutphotos.interrupted.scanbody = 내 저널에 들어간 것은 없습니다. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.interrupted.scanheading = 스캔을 완료하지 못했습니다

macos.desktopimportpage.takeoutphotos.issue.cloud.body = solstone 앱은 다운로드가 시작되지 않도록 클라우드에만 있는 자리 표시자를 열지 않습니다. 먼저 전체 내보내기 파일을 로컬에 다운로드한 다음 다시 선택하세요.

macos.desktopimportpage.takeoutphotos.issue.cloud.heading = { $count ->
   *[other] 파일 { $display }개가 이 mac에 다운로드되어 있지 않습니다
}

macos.desktopimportpage.takeoutphotos.issue.gap.bodyplural = Google 테이크아웃은 사진과 그 날짜 파일을 서로 다른 분할 파일에 넣을 수 있습니다. 모든 분할 파일에서 사진과 날짜 파일이 짝이 맞도록, 스캔하기 전에 분할 파일 { $missing }번을 추가하세요.

macos.desktopimportpage.takeoutphotos.issue.gap.bodysingular = Google 테이크아웃은 사진과 그 날짜 파일을 서로 다른 분할 파일에 넣을 수 있습니다. 모든 분할 파일에서 사진과 날짜 파일이 짝이 맞도록, 스캔하기 전에 분할 파일 { $missing }번을 추가하세요.

macos.desktopimportpage.takeoutphotos.issue.gap.headingplural = 분할 파일 { $missing }번이 없습니다

macos.desktopimportpage.takeoutphotos.issue.gap.headingsingular = 분할 파일 { $missing }번이 없습니다

macos.desktopimportpage.takeoutphotos.issue.location.body = 바로 가기, 별칭 또는 네트워크 폴더가 아닌, 로컬 드라이브에 있는 파일이나 폴더를 선택하세요. 복사된 것은 없습니다.

macos.desktopimportpage.takeoutphotos.issue.location.heading = 지원되지 않는 내보내기 파일 위치

macos.desktopimportpage.takeoutphotos.issue.mixed.body = 하나의 Google 테이크아웃 내보내기에서 나온, 번호가 서로 다른 ZIP 또는 TGZ 분할 파일을 선택하세요.

macos.desktopimportpage.takeoutphotos.issue.mixed.heading = 이 분할 파일들은 함께 스캔할 수 없습니다

macos.desktopimportpage.takeoutphotos.issue.notphotos.body = solstone 앱이 선택한 항목에서 Google Photos 내보내기 파일을 찾지 못했습니다. 파일은 그대로 유지됩니다.

macos.desktopimportpage.takeoutphotos.issue.notphotos.bodysuggested = Google Photos가 아니라 { $kind } 파일로 보입니다. 대신 "파일 선택…"으로 선택하세요.

macos.desktopimportpage.takeoutphotos.issue.notphotos.heading = 여기에서 Google Photos를 찾을 수 없습니다

macos.desktopimportpage.takeoutphotos.issue.pickerlimit.body = 분할 압축 파일은 한 번에 128개까지 선택할 수 있으므로, 앞서 선택한 분할 파일을 포함해 이 선택이 지워졌습니다. "분할 파일 더 추가…"를 사용해 모든 분할 파일을 한 번에 128개까지 나누어 다시 선택한 다음, 스캔을 한 번만 시작하세요. 이 한도 때문에 새 내보내기가 필요한 것은 아니며, 이전 가져오기와 일시 중지된 가져오기는 그대로 유지됩니다.

macos.desktopimportpage.takeoutphotos.issue.pickerlimit.heading = 한 번에 선택한 분할 압축 파일이 너무 많습니다

macos.desktopimportpage.takeoutphotos.issue.unreadable.body = solstone 앱이 이 로컬 내보내기 파일을 열지 못했습니다. 로컬 드라이브에 있는 읽을 수 있는 파일인지 확인한 다음 다시 시도하세요. 복사된 것은 없습니다.

macos.desktopimportpage.takeoutphotos.issue.unreadable.heading = 선택한 항목을 읽지 못했습니다

macos.desktopimportpage.takeoutphotos.picker.helper = 한 내보내기의 ZIP 또는 TGZ 분할 파일을 모두 선택하거나, 압축을 푼 Google 테이크아웃 폴더를 선택하세요.

macos.desktopimportpage.takeoutphotos.preparing.archives = { $count ->
   *[other] 분할 압축 파일 { $display }개 선택됨({ $size })
}

macos.desktopimportpage.takeoutphotos.preparing.folder = 압축을 푼 내보내기 폴더: { $folder }

macos.desktopimportpage.takeoutphotos.preparing.tgznote = TGZ 분할 파일은 처음부터 끝까지 차례로 읽습니다. 그래서 스캔할 때와 선택된 사진을 가져올 때 각각 한 번씩 로컬에서 압축 파일을 읽습니다.

macos.desktopimportpage.takeoutphotos.preparing.unknowntotal = { $count ->
   *[other] 분할 파일 { $parts }번을 선택했습니다. Google 테이크아웃은 내보내기에 분할 파일이 몇 개인지 알려 주지 않으므로, 남은 분할 파일이 있으면 스캔하기 전에 추가하세요.
}

macos.desktopimportpage.takeoutphotos.prescan.disclosure = 내보내기 파일은 원래 위치에 그대로 있으며 계속 기본 사본으로 남습니다. solstone 앱은 압축 파일 전체를 절대 복사하지 않으며, 기억에 남는 사진만 작은 사본으로 들어옵니다. 큰 내보내기 파일은 로컬에서 읽는 데 시간이 걸릴 수 있습니다.

macos.desktopimportpage.takeoutphotos.recap.leftout = { $count ->
   *[other] 선택된 사진 { $display }장은 이전에 내 저널에서 제외되어 이번에도 들어오지 않았습니다.
}

macos.desktopimportpage.takeoutphotos.recap.matched = { $count ->
   *[other] 선택된 사진 { $display }장은 이미 내 저널에 있는 사진과 일치하여 연결된 상태로 유지됩니다.
}

macos.desktopimportpage.takeoutphotos.recap.none = 아직 도착한 새 사진이 없습니다.

macos.desktopimportpage.takeoutphotos.recap.received = { $count ->
   *[other] 사진 { $display }장은 이미 내 저널에 도착했으며 그대로 유지됩니다.
}

macos.desktopimportpage.takeoutphotos.recap.suppressed = { $count ->
   *[other] 선택된 사진 { $display }장은 이전에 내 저널에서 제거되어 이번에도 들어오지 않았습니다.
}

macos.desktopimportpage.takeoutphotos.review.body = 스캔이 끝났습니다. 항목이 들어오기 전에 내 저널에서 선택된 사진, 날짜 범위, 세부 정보를 검토하세요. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.review.bodyresuming = 변경하지 않은 내보내기 파일의 재스캔이 끝났습니다. 남은 사진을 가져오려면 내 저널에서 확인하세요. 내보내기 파일은 원래 위치에 그대로 있습니다.

macos.desktopimportpage.takeoutphotos.review.heading = 내 저널에서 검토할 준비가 됨

macos.desktopimportpage.takeoutphotos.review.headingresuming = 내 저널에서 확인할 준비가 됨

macos.desktopimportpage.takeoutphotos.scan.localdetail = 로컬에서 사진 세부 정보를 읽고 날짜를 맞추고 있습니다. 아직 가져온 사진은 없습니다.

macos.desktopimportpage.takeoutphotos.scan.localheading = 내보내기 파일을 제자리에서 스캔하는 중…

macos.desktopimportpage.takeoutphotos.scan.partcounter = 분할 파일 { $total }개 중 { $done }번째

macos.desktopimportpage.takeoutphotos.scan.photoschecked = { $count ->
   *[other] 사진 { $display }장 확인함
}

macos.desktopimportpage.takeoutphotos.scan.photosfound = { $count ->
   *[other] 사진 { $display }장 찾음
}

macos.desktopimportpage.takeoutphotos.scan.selectingdetail = 내 저널이 그 세부 정보로 어떤 사진이 내 하루하루에 어울리는지 선택하고 있습니다. 아직 가져온 사진은 없습니다.

macos.desktopimportpage.takeoutphotos.scan.selectingheading = 내 저널과 함께 기억에 남는 사진을 선택하는 중…

macos.desktopimportpage.takeoutphotos.scan.unreadableskipped = { $count ->
   *[other] 읽을 수 없는 항목 { $display }개 건너뜀
}

macos.desktopimportpage.takeoutphotos.scan.unsupportedskipped = { $count ->
   *[other] 지원되지 않는 형식의 사진 { $display }장 건너뜀
}

macos.desktopimportpage.takeoutphotos.tile.attention = Google 테이크아웃 사진 · 이유를 보려면 가져오기 열기

macos.desktopimportpage.takeoutphotos.tile.paused = Google 테이크아웃 사진

macos.desktopimportpage.takeoutphotos.tile.review = Google 테이크아웃 사진 검토

macos.desktopimportpage.takeoutphotos.tile.scanning = Google 테이크아웃 사진

macos.desktopimportpage.takeoutphotos.tile.scanningword = 스캔 중

macos.desktopimportpage.takeoutphotos.tile.sending = { $count ->
   *[other] Google 테이크아웃 사진 { $totalDisplay }장 중 { $doneDisplay }장
}

macos.desktopimportpage.takeoutphotos.transfer.arrived = { $count ->
   *[other] 사진 { $display }장이 내 저널에 도착했습니다.
}

macos.desktopimportpage.takeoutphotos.transfer.availability = 내 저널이 보관하는 사진은 내 저널이 설명을 마치면 해당 날짜에 표시됩니다.

macos.desktopimportpage.takeoutphotos.transfer.heading = 선택된 사진 가져오는 중…

macos.desktopimportpage.takeoutphotos.transfer.linked = { $count ->
   *[other] 사진 { $display }장은 이미 내 저널에 있는 사진과 일치하여, 사본을 더 추가하지 않고 연결했습니다.
}

macos.desktopimportpage.takeoutphotos.transfer.progressarrived = { $count ->
   *[other] 사진 { $totalDisplay }장 중 { $doneDisplay }장이 내 저널에 도착함
}

macos.desktopimportpage.takeoutphotos.transfer.progressfinished = { $count ->
   *[other] 선택된 사진 { $totalDisplay }장 중 { $doneDisplay }장 완료
}

macos.desktopimportpage.takeoutphotos.transfer.tgznote = TGZ 압축 파일에서 선택된 사진을 로컬로 읽고 있습니다.

macos.desktopimportpage.takeoutphotos.transfer.unreadableskipped = { $count ->
   *[other] 스캔하는 동안 읽을 수 없는 항목 { $display }개를 건너뛰었습니다.
}

macos.desktopimportpage.takeoutphotos.transfer.unsupportedskipped = { $count ->
   *[other] 스캔하는 동안 지원되지 않는 형식의 사진 { $display }장을 건너뛰었습니다.
}

macos.desktopimportpage.takeoutphotos.unsupported.body = 제자리 Google 테이크아웃 스캔에서 사진을 선택하려면 내 저널을 업데이트해야 합니다. 내보내기 파일은 원래 위치에 그대로 있으며 복사되지 않습니다.

macos.desktopimportpage.takeoutphotos.unsupported.heading = Google 테이크아웃 사진을 가져오려면 내 저널을 업데이트하세요

macos.desktopimportpage.thecopyisalreadygonesothisonlyclearsitfromher = 사본은 이미 없으므로 여기에서만 지워집니다.

macos.desktopimportpage.thecopyonthisdeviceismissing = 이 기기에 있던 사본을 찾을 수 없습니다

macos.desktopimportpage.thereisntenoughroomonthisdevice = 이 기기에 공간이 부족합니다

macos.desktopimportpage.thiscouldntbereadadditagain = 읽지 못했습니다. 다시 추가하세요

macos.desktopimportpage.thisdevicecantconvertthisphoto = 이 기기에서 이 사진을 변환할 수 없습니다

macos.desktopimportpage.thisremovesthecopyonthisdevicesoitwontreachyo = 이 기기에 있는 사본을 삭제하므로 내 저널에 전달되지 않습니다.

macos.desktopimportpage.thisremovesthecopyonthisdeviceyourjournalmays = 이 기기에 있는 사본을 삭제합니다. 내 저널에 대기 중인 사본은 직접 버리거나 만료될 때까지 그대로 남습니다.

macos.desktopimportpage.tilediscovery.plural = { $count ->
   *[other] 내보내기 파일로 보이는 항목 { $count }개
}

macos.desktopimportpage.tilediscoverya11y.plural = { $count ->
   *[other] 가져오기, 내보내기 파일로 보이는 항목 { $count }개
}

macos.desktopimportpage.tilefiles.plural = { $count ->
   *[other] 파일 { $count }개
}

macos.desktopimportpage.tileitems.plural = { $count ->
   *[other] 항목 { $count }개
}

macos.desktopimportpage.tileprogress = { $total } 중 { $sent }

macos.desktopimportpage.tileprogressmore.plural = { $count ->
   *[other] { $total } 중 { $sent } · { $count }개 더 대기 중
}

macos.desktopimportpage.tileready.plural = { $count ->
   *[other] 내 저널에 { $count }건 준비됨
}

macos.desktopimportpage.tilevalue = { $state }. { $subline }.

macos.desktopimportpage.tilewaiting.plural = { $count ->
   *[other] { $count }개 대기 중
}

macos.desktopimportpage.trynow = 지금 시도

macos.desktopimportpage.trynowitem = 지금 시도, { $name }

macos.desktopimportpage.uploadexpired = 완료되지 않은 이 가져오기는 더 이상 내 저널에서 대기하고 있지 않습니다. 처음부터 시작하려면 다시 시도하세요.

macos.desktopimportpage.waiting = 대기 중

macos.desktopimportpage.waitingforjournal = 내 저널을 기다리는 중

macos.desktopimportpage.waitingforreconnect = 내 저널이 다시 연결되기를 기다리고 있습니다.

macos.desktopimportpage.waitingforyourreview = 검토 대기 중

macos.desktopimportpage.waitingtogotoyourjournal = 내 저널로 전송 대기 중

macos.desktopimportpage.yourjournalcanttakethiskindoffile = 내 저널은 이런 종류의 파일을 받을 수 없습니다

macos.desktopimportpage.yourjournalstoppedacceptingthisdeviceimportsw = 내 저널이 더 이상 이 기기의 연결을 허용하지 않습니다. 가져오기 항목은 다시 페어링할 때까지 여기에서 대기합니다.

macos.desktopshellchrome.closed = 닫힘

macos.desktopshellchrome.open = 열림

macos.desktopshellchrome.sidebar = 사이드바

macos.desktopsource.goesalongwithit = 함께 받는 항목

macos.desktopsource.lasttakenin = 마지막으로 받은 시각

macos.desktopsource.leftout = 제외됨

macos.desktopsource.microphones = 마이크

macos.desktopsource.sofar = 지금까지

macos.desktopsource.thislistappliesto = 이 목록은 활동에도 적용됩니다

macos.desktopsource.thislistappliesto2 = 이 목록은 활동과 브라우저에도 적용됩니다

macos.desktopsource.thislistappliesto3 = 이 목록은 화면과 활동에도 적용됩니다

macos.glow.close.a11y = glow 닫기

macos.glow.editor.placeholder.a11y = 입력한 생각

macos.glow.guide.desktop.body = 음성 모드에서는 마이크가 켜져 있으며, 공유하는 내용은 곧바로 내 저널에 들어갑니다. glow는 내 저널에 내 목소리를 알려 주기도 합니다.

macos.glow.guide.desktop.cta = 확인

macos.glow.guide.desktop.title = glow 작동 방식

macos.glow.guide.footer.desktop = 입력하면 마이크가 음소거됩니다. 다른 창으로 전환하거나, 창을 최소화하거나, 화면을 잠가도 glow가 끝납니다.

macos.glow.guide.footer.shortcuts.desktop = glow 설정에서 단축키를 지정하면 어디서나 glow를 열 수도 있습니다.

macos.glow.guide.mic.muted.a11y = 마이크 음소거됨

macos.glow.guide.mic.on.a11y = 마이크 켜짐

macos.glow.guide.motion.pause.a11y = 애니메이션 일시 중지

macos.glow.guide.motion.play.a11y = 애니메이션 재생

macos.glow.guide.tile.finish.caption.mac = esc, ⌘W 또는 오른쪽 위에 마우스를 올리면 나오는 ×

macos.glow.guide.tile.finish.title = 마치기

macos.glow.guide.tile.open.caption.mac = 앱에서 ⌘G · 메뉴 막대

macos.glow.guide.tile.open.title = glow 열기

macos.glow.guide.tile.type.caption.desktop = 가운데 클릭 또는 입력 시작

macos.glow.guide.tile.type.title = 대신 입력하기

macos.glow.guide.tile.voice.caption.mac = 가장자리 클릭 또는 ⌘⇧M

macos.glow.guide.tile.voice.title = 음성으로 돌아가기

macos.glow.home.action.hint.desktop = 말하거나 내 저널에 입력할 수 있는 비공개 공간을 엽니다

macos.glow.menu.item = glow 열기

macos.glow.mode.type.a11y = 입력으로 전환

macos.glow.mode.voice.a11y = 음성으로 전환

macos.glow.name = glow

macos.glow.settings.guide.button = glow 작동 방식 보기

macos.glow.settings.inputs.heading = 입력 장치

macos.glow.settings.mic.default = 시스템 기본값

macos.glow.settings.mic.denied = 마이크 접근 꺼짐

macos.glow.settings.mic.label = 마이크

macos.glow.settings.mic.listfailed = 마이크 목록을 불러오지 못했습니다

macos.glow.settings.mic.none = 마이크를 찾을 수 없습니다

macos.glow.settings.mic.selectedmissing = { $name } 연결되지 않음

macos.glow.settings.openossettings = 설정 열기

macos.glow.settings.savefailed = glow 설정을 저장하지 못했습니다. 잠시 후 다시 시도하세요.

macos.glow.settings.scene.garden = 정원

macos.glow.settings.scene.heading = 배경

macos.glow.settings.scene.stars = 별

macos.glow.settings.sensitivity.heading = 음성 감도

macos.glow.settings.sensitivity.help = 작은 목소리에 배경이 얼마나 강하게 반응하는지 정합니다.

macos.glow.settings.sensitivity.reset = 3x로 초기화

macos.glow.settings.shortcut.heading = 단축키

macos.glow.settings.shortcut.help = 이 컴퓨터 어디서나 glow를 엽니다.

macos.glow.settings.title = glow

macos.glow.state.micdenied.desktop = 마이크 꺼짐 · 입력만 가능

macos.glow.state.miclost = 마이크 연결 끊김 · 입력으로 전환됨

macos.glow.state.micmissing = 마이크를 찾을 수 없음 · 입력만 가능

macos.glow.state.micselectedmissing = 선택한 마이크가 연결되지 않음 · 입력만 가능

macos.glow.state.micunavailable = 마이크를 사용할 수 없음 · 입력만 가능

macos.glow.state.notready = 이 기기에서는 glow가 아직 준비되지 않았습니다. 내 저널에서 필요한 것을 받아 설정을 마쳐야 합니다.

macos.glow.state.openfailed = 지금은 glow를 열지 못했습니다. 잠시 후 다시 시도하세요.

macos.glow.state.savefailed.generic = 이 기기에 glow를 저장하지 못했습니다. 잠시 후 다시 시도하세요.

macos.glow.state.savefailed.storagefull = 저장 공간이 가득 차서 glow를 저장하지 못했습니다. 이 기기의 공간을 확보한 다음 다시 시도하세요.

macos.glow.state.sendconflict = glow 하나를 내 저널에 추가하지 못해 이 기기에 남아 있습니다.

macos.importlogic.yourjournalcouldntacceptthis = 내 저널이 이 항목을 받지 못했습니다.

macos.info.cfbundledisplayname = solstone

macos.info.cfbundlename = solstone

macos.info.nsappleeventsusagedescription = solstone 앱은 메모를 가져올 때 이 mac의 Apple 메모에서 메모를 읽으며, 그 모두가 내 저널에 들어갑니다.

macos.info.nsdesktopfolderusagedescription = solstone 앱은 스크린샷을 켜면 데스크탑 폴더의 스크린샷을 받고, 폴더를 선택하면 그 폴더의 메모와 파일을 받으며, 요청하면 데스크탑 폴더에 내보내기 파일이 있는지 확인합니다. 선택한 것만 내 저널에 들어갑니다.

macos.info.nsdocumentsfolderusagedescription = solstone 앱은 요청하면 문서 폴더에 내보내기 파일이 있는지 확인하고, 폴더를 선택하면 그 폴더의 메모, 스크린샷 또는 파일을 받습니다. 선택한 것만 내 저널에 들어갑니다.

macos.info.nsdownloadsfolderusagedescription = solstone 앱은 요청하면 다운로드 폴더에 내보내기 파일이 있는지 확인하고, 폴더를 선택하면 그 폴더의 메모, 스크린샷 또는 파일을 받습니다. 선택한 것만 내 저널에 들어갑니다.

macos.info.nshumanreadablecopyright.mark = © 2026 { $company }. All rights reserved.

macos.info.nslocalnetworkusagedescription = solstone 앱은 앱에 공유한 것을 받고, 그 모두가 내 저널에 들어갑니다.

macos.info.nsmicrophoneusagedescription = solstone 앱은 앱에 공유한 것을 받고, 그 모두가 내 저널에 들어갑니다.

macos.info.nsphotolibraryusagedescription = solstone 앱은 사진 보관함에 있는 사진의 세부 정보를 읽고, 내 저널이 고른 사진의 작은 사본만 받아 내 저널에 추가합니다. 사진 보관함의 내용은 변경되지 않으며, 가려진 사진은 절대 읽지 않습니다.

macos.info.nsscreencaptureusagedescription = solstone 앱은 앱에 공유한 것을 받고, 그 모두가 내 저널에 들어갑니다.

macos.info.nssystemaudiorecordingusagedescription = solstone 앱은 앱에 공유한 것을 받고, 그 모두가 내 저널에 들어갑니다.

macos.journalauth.callback.received = 이 탭을 닫고 내 저널로 돌아가 결과를 확인할 수 있습니다.

macos.journalauth.callback.rejected = 이 페이지에서 로그인을 완료하지 못했습니다. 내 저널로 돌아가 진행 상태를 확인하거나, 거기에서 다시 시작하세요.

macos.desktopsource.computersoundtakesin = 통화와 미디어를 포함해 mac에서 재생되는 소리를 받으며, 그 모두가 내 저널에 들어갑니다.

macos.uicopy.microphoneandcomputersound = 마이크와 컴퓨터 소리

macos.uicopy.screenandcomputersound = 화면과 컴퓨터 소리

macos.uicopy.sourceunavailableformat = 사용할 수 없음: { $unavailable }. 실행 중: { $running }.

macos.journallocalhttpclient.noanswer = 응답 없음:{ $slot0 }{ $value0 }

macos.journallocalhttpclient.status = 상태 코드{ $slot0 }{ $value0 }:{ $slot1 }{ $value1 }

macos.journallocalhttpclient.theanswerheldno = 응답에 사용할 수 있는 링크가 없었습니다

macos.journalupdatedestinationview.openingjournal = 저널 여는 중…

macos.journalupdatedestinationview.openjournalapp = 저널 앱 열기

macos.journalwindow.exitfullscreen = 전체 화면 종료

macos.logs.exportfailed = 이 mac의 최근 로그를 읽지 못했습니다. 다시 시도하세요.

macos.logs.previewsubset = 항목 { $total }개 중 최신 { $shown }개를 표시하고 있습니다. 저장하면 모든 항목이 포함됩니다.

macos.migration.checkingforthejournalapp = 저널 앱을 찾는 중

macos.migration.checkingthejournalapp = 저널 앱을 확인하는 중

macos.migration.checkingthesavedjournalkey = 저장된 저널 키를 확인하는 중

macos.migration.couldntfindapplicationssolstonedidnot = /Applications 폴더를 찾지 못했습니다. solstone은 내 저널 연결을 변경하지 않았습니다.

macos.migration.gettingjournalready = 저널 준비 중

macos.migration.gettingthejournalapp = 저널 앱 다운로드 중

macos.migration.installingthejournalapp = 저널 앱 설치 중

macos.migration.journaldidntfinishsetupintime = 저널 앱이 제시간에 초기 설정을 마치지 못했습니다. solstone은 내 저널 연결을 변경하지 않았습니다.

macos.migration.journalhandoffcouldntfinishsolstonedid = 저널 넘겨주기를 완료하지 못했습니다. solstone은 내 저널 연결을 변경하지 않았습니다.

macos.migration.journalhandoffstoppedsolstonedidnotchange = 저널 넘겨주기가 중지되었습니다. solstone은 내 저널 연결을 변경하지 않았습니다.

macos.migration.journalisstillopenquitjournaland = 저널 앱이 아직 열려 있습니다. 저널 앱을 종료한 다음 다시 시도하세요.

macos.migration.linkingsolstonetothejournalapp = solstone을 저널 앱에 연결하는 중

macos.migration.openingjournal = 저널 여는 중

macos.migration.preparingyourjournal = 내 저널 준비 중

macos.migration.readytomoveyourjournalintoits = 내 저널을 전용 앱으로 옮길 준비가 됨

macos.migration.sendingkeptsegmentstoyourjournal = 보관된 구간을 내 저널로 보내는 중

macos.migration.solstonecouldntfindyourjournalfolder = solstone이 내 저널 폴더를 찾지 못했습니다. 설정을 열고 내 저널을 다시 선택하세요.

macos.migration.thejournalappisntavailableyet = 저널 앱을 아직 사용할 수 없습니다. solstone이 모든 것을 이 mac에 안전하게 보관하고 있습니다

macos.migration.thisjournaldidntacceptsolstones = 이 저널이 solstone의 저장된 키를 허용하지 않았습니다. solstone은 내 저널 연결을 변경하지 않았습니다.

macos.migration.waitingforjournaltofinishsetup = 저널 앱이 초기 설정을 마치기를 기다리는 중

macos.migration.yourjournalappisready = 저널 앱이 준비되었습니다

macos.pause.deckhours = { $count ->
   *[other] 일시 중지됨, { $count }시간 남음
}

macos.pause.deckhoursminutes = { $count ->
   *[other] 일시 중지됨, { $count }시간 { $minutes }분 남음
}

macos.pause.hoursleft = { $count ->
   *[other] 일시 중지됨, { $count }시간 남음
}

macos.pause.hoursminutesleft = { $count ->
   *[other] 일시 중지됨, { $count }시간 { $minutes }분 남음
}

macos.pause.minutesleft = { $count ->
   *[other] 일시 중지됨, { $count }분 남음
}

macos.pause.secondsleft = { $count ->
   *[other] 일시 중지됨, { $count }초 남음
}

macos.pausemanager.hrs = { $value0 }시간{ $slot0 }

macos.pausemanager.hrsmins = { $value0 }시간{ $slot0 }{ $value1 }분{ $slot1 }{ $slot2 }

macos.pausemanager.mins.plural = { $count ->
   *[other] { $count }분
}

macos.pausemanager.n1hr = 1시간

macos.pausemanager.secs = { $value0 }초{ $slot0 }

macos.screenshot.accesstoyourfolder = solstone 앱의 { $name } 폴더 접근 권한이 꺼져 있습니다.

macos.screenshot.allofit = 전체

macos.screenshot.allow = 허용

macos.screenshot.ascreenshotalreadyin = 이미 내 저널에 있는 스크린샷은 폴더에서 삭제해도 내 저널에 남습니다.

macos.screenshot.ascreenshotcopiedto = 클립보드에 복사한 스크린샷은 저장되지 않으므로 들어오지 않습니다.

macos.screenshot.checking = 확인 중…

macos.screenshot.chooseafolder = 폴더 선택…

macos.screenshot.choosehowfarback = 얼마나 이전까지 가져올지 선택한 다음 가져오세요.

macos.screenshot.couldntcountyour = 스크린샷 수를 세지 못했습니다.

macos.screenshot.folder = 폴더

macos.screenshot.folderunreadable = 지금은 { $name } 폴더를 읽을 수 없습니다.

macos.screenshot.from = { $line }에서

macos.screenshot.frombeforetoday = 오늘 이전 항목

macos.screenshot.lastchecked = 마지막으로 확인한 시각

macos.screenshot.moreaboutthis = 자세한 내용

macos.screenshot.nothingfrombeforetoday = 오늘 이전 항목 가져오지 않음

macos.screenshot.onlywhatthesolstone = solstone 앱이 스크린샷으로 알아볼 수 있는 것만 들어옵니다.

macos.screenshot.opensystemsettings = 시스템 설정 열기

macos.screenshot.otherfilesinstay = { $name } 폴더에 있는 다른 파일은 원래 위치에 그대로 있습니다.

macos.screenshot.otherfilesonyour = { $name }에 있는 다른 파일은 원래 위치에 그대로 있습니다.

macos.screenshot.pageprogresscount = { $count ->
   *[other] { $count }장 중 { $done }장 처리 완료
}

macos.screenshot.screenshots2 = 스크린샷

macos.screenshot.screenshotsalreadyinyour = 이미 내 저널에 있는 스크린샷은 다시 가져오지 않습니다.

macos.screenshot.screenshotsnowsaveto = 이제 스크린샷이 { $name } 폴더에 저장됩니다. solstone 앱에 그 폴더에 대한 접근 권한이 필요합니다.

macos.screenshot.screenshotsonthismac = 이 mac의 스크린샷은 { $name } 폴더에 저장됩니다. solstone 앱에 그 폴더에 대한 접근 권한이 필요합니다.

macos.screenshot.screenshotsyoutakewhile = 일시 중지된 동안 찍은 스크린샷은 들어오지 않습니다.

macos.screenshot.startfromtoday = 오늘부터 시작

macos.screenshot.thelast30days = 지난 30일

macos.screenshot.thelast6months = 지난 6개월

macos.screenshot.thelastyear = 지난 1년

macos.screenshot.waitingforajournal = 저널 업데이트를 기다리고 있습니다. 스크린샷은 이 mac에서 대기합니다.

macos.screenshot.waitingtogoto = 내 저널로 전송 대기 중

macos.screenshot.whatsalreadyin = 이미 내 저널에 있는 것은 이 소스를 일시 중지하거나 꺼도 그대로 남습니다.

macos.screenshot.whilethisison = 이 소스가 켜져 있는 동안 solstone 앱은 이 mac에서 찍은 스크린샷을 받으며, 내 저널은 각 스크린샷을 찍은 시각에 맞춰 분 단위로 보관합니다.

macos.screenshot.youllseehow = 스크린샷이 들어오기 전에 몇 장이 있는지 볼 수 있습니다.

macos.screenshotcopy.screenshots.plural = { $count ->
   *[other] 스크린샷 { $display }장
}

macos.settingsview.activitykeepsgoingwhenyoupauseandwhenscreenan = 일시 중지하거나 화면 소스가 꺼져 있어도 활동은 계속됩니다.

macos.settingsview.addsappnameswindowtitlesandactiveoridletimeto = 앱 이름, 창 제목, 활동 중인 시간과 활동이 없는 시간을 내 저널에 추가하며,{ $slot0 }{ $value0 } 권한을 허용하면 브라우저 주소도 추가합니다. 화면 소스와 함께 시작되고 일시 중지됩니다.

macos.settingsview.allowforactivity = 활동에{ $slot0 }{ $value0 }{ $slot1 }허용

macos.settingsview.appname = 앱 이름

macos.settingsview.atypednameworksonlywhenitmatchestheappsnameex = 직접 입력한 이름은 현재 열려 있는 앱에 표시된 앱 이름과 정확히 일치할 때만 적용됩니다.

macos.settingsview.calculating = 계산 중

macos.settingsview.checkedonsafari27chrome154edge154andbrave196s = 영어로 설정된 Safari 27, Chrome 154, Edge 154, Brave 1.96에서 확인했습니다. 브라우저 업데이트나 다른 언어로 제목이 달라질 수 있으며, 그러면 그 브라우저의 시크릿 창이 내 저널에 들어갈 수 있습니다. 이 브라우저들에서 새로 연 창은 확인하는 동안 잠시 내 저널에서 제외됩니다. 이 설정을 끄면 창 제목을 더 이상 읽지 않습니다. 접근 권한도 제거하려면 시스템 설정의 개인정보 보호 및 보안에 있는{ $slot0 }{ $value0 }에서 solstone을 제거하세요.

macos.settingsview.disablemicrophone = 마이크 끄기

macos.settingsview.pausescreenandaudiowhileprotectedvideoisonscr = 보호된 동영상이 화면에 있는 동안 화면과 오디오 일시 중지

macos.settingsview.pausesscreenandaudiowhilesupportedstreamingvi = 지원되는 스트리밍 동영상 앱이나 웹사이트가 보이는 동안 화면과 오디오를 일시 중지하여, 동영상이 검게 나오지 않도록 합니다. 서비스와 창 제목을 적은 짧은 메모가 내 저널에 들어갑니다.

macos.settingsview.silencemusicincomputersound = 컴퓨터 소리에서 음악 무음 처리

macos.settingsview.silencesportionsofcomputersoundwheremusicisde = 컴퓨터 소리에서 음악이 감지되고 말소리는 없는 부분을 무음 처리합니다.

macos.settingsview.thisneedsopenssystemsettings = 이 설정을 사용하려면 { $value0 } 권한이 필요합니다. solstone은 이 권한으로 이 브라우저들이 손쉬운 사용 도구에 제공하는 창 제목을 읽고, 접근이 제대로 되는지 확인합니다. 권한을 허용하면 활동도 브라우저 주소를 내 저널에 추가할 수 있으며, 이 동작은 활동에서 끌 수 있습니다. 이 브라우저들이 아직 허용되지 않았으면 이 설정을 켤 때 시스템 설정이 열립니다.

macos.settingsview.thisneedssolstoneusesittoreadthewindowtitlest = 이 설정을 사용하려면{ $slot0 }{ $value0 } 권한이 필요합니다. solstone은 이 권한으로 이 브라우저들이 손쉬운 사용 도구에 제공하는 창 제목을 읽고, 접근이 제대로 되는지 확인합니다. 권한을 허용하면 활동도 브라우저 주소를 내 저널에 추가할 수 있으며, 이 동작은 활동에서 끌 수 있습니다. 이 설정을 켜면 권한을 요청합니다.

macos.settingsview.turningthisonasksforsolstoneusesittoreadthese = 이 설정을 켜면{ $slot0 }{ $value0 } 권한을 요청합니다. solstone은 이 권한으로 이 브라우저들의 창 제목을 읽고, 접근이 제대로 되는지 확인합니다. 권한을 허용하면 활동도 브라우저 주소를 내 저널에 추가할 수 있으며, 이 동작은 활동에서 끌 수 있습니다.

macos.settingsview.turningthisonneedsopenssystemsettings = 이 설정을 켜려면 { $value0 } 권한이 필요하며, 이 브라우저들이 아직 허용되지 않았으면 시스템 설정이 열립니다. solstone은 이 권한으로 이 브라우저들의 창 제목을 읽고, 접근이 제대로 되는지 확인합니다. 권한을 허용하면 활동도 브라우저 주소를 내 저널에 추가할 수 있으며, 이 동작은 활동에서 끌 수 있습니다.

macos.settingsview.waitingforallowsolstoneinsystemsettingsitasks = { $value0 } 권한을{ $slot0 }기다리고 있습니다. 시스템 설정에서 solstone을 허용하세요. 이때 mac 암호를 입력해야 합니다. 그때까지 Safari, Chrome, Edge, Brave의 시크릿 창은 내 저널에 들어갑니다.

macos.settingsview.waitingforbrowsersinsystemsettings = { $value0 } 권한을 기다리고 있습니다. 시스템 설정에서 이 브라우저들에 대해 solstone을 허용하세요. 그때까지 Safari, Chrome, Edge, Brave의 시크릿 창은 내 저널에 들어갑니다.

macos.setupdownloadfooter.cancelled = 취소됨

macos.setupdownloadfooter.downloading = 다운로드 중…

macos.setupdownloadfooter.ready = 준비됨

macos.setupscreenframe.screen = 화면

macos.shortcut.key = 키{ $code }

macos.shortcut.space = Space

macos.social.join.discard = 초대 버리기

macos.social.join.feedback.needsupdate = 방금 확인했습니다. 내 저널에서 여전히 이 초대를 열 수 없습니다.

macos.social.join.feedback.notready = 방금 확인했습니다. 내 저널을 아직 설정하거나 복원하고 있습니다.

macos.social.join.feedback.unreachable = 지금은 내 저널을 확인하지 못했습니다. 초대는 여전히 이 기기에 저장되어 있습니다. 잠시 후 다시 시도하세요.

macos.social.join.needsupdate.body = 이 초대를 열려면 공유를 지원하는 더 새로운 버전의 내 저널이 필요합니다. 초대는 이 기기에 저장되어 있으므로 다시 받지 않아도 됩니다. 내 저널을 업데이트한 다음 다시 시도하세요.

macos.social.join.needsupdate.title = 내 저널에서 아직 이 초대를 열 수 없습니다

macos.social.join.notready.body = 내 저널을 아직 설정하거나 복원하고 있습니다. 초대는 이 기기에 저장되어 있으므로 다시 받지 않아도 됩니다. 내 저널에서 마친 다음 다시 시도하세요.

macos.social.join.notready.title = 내 저널이 아직 준비되지 않았습니다

macos.source.hours = { $count ->
   *[other] { $display }시간
}

macos.status.deliveredempty = 마지막으로 내 저널에 추가됨: { $relative } · 대기 중인 항목 없음

macos.status.deliveredwaitingcount = { $count ->
   *[other] 마지막으로 내 저널에 추가됨: { $relative } · { $count }개 대기 중
}

macos.status.footerattention = { $count ->
   *[other] 모든 것이 이 mac에 남음 · 권한 확인 필요 · 마이크 { $count }개
}

macos.status.footergranted = { $count ->
   *[other] 모든 것이 이 mac에 남음 · 권한 허용됨 · 마이크 { $count }개
}

macos.status.neverempty = 아직 추가된 항목 없음 · 대기 중인 항목 없음

macos.status.neverwaitingcount = { $count ->
   *[other] 아직 추가된 항목 없음 · { $count }개 대기 중
}

macos.status.relinkwaiting = { $count ->
   *[other] 구간 { $count }개가 이 mac에서 대기 중입니다. 동기화를 재개하려면 저널 설정에서 다시 페어링하세요.
}

macos.terminalcontinuityplan.status = 상태 코드{ $slot0 }{ $value0 }

macos.uicopy.allowbrowsershelp = 시스템 설정에서 + 버튼을 클릭하고 solstone을 선택한 다음 "앱 선택"을 클릭하세요. { $value0 } 앱을 추가하고, "먼저 물어보기" 대신 "항상"을 선택하세요.

macos.uicopy.allowfirstsosolstonecantellwhichwebsiteawindo = 먼저{ $slot0 }{ $value0 } 권한을{ $slot1 }허용하세요. 그래야 solstone이 창에 어떤 웹사이트가 표시되는지 알 수 있습니다.

macos.uicopy.allowmorebrowsershelp = 시스템 설정에서 solstone 옆의 ⓘ 버튼을 클릭하고, { $value0 } 앱이 없으면 추가한 다음 "먼저 물어보기" 대신 "항상"을 선택하세요.

macos.uicopy.and = { $value0 }{ $slot0 }및{ $slot1 }{ $value1 }

macos.uicopy.brave = Brave

macos.uicopy.cantfindthesolstoneapp = solstone 앱을 찾을 수 없습니다

macos.uicopy.checkedinsafarichromeedgeandbravefirefoxother = Safari, Chrome, Edge, Brave에서 확인하며, Firefox와 Firefox Beta에서는 162 버전부터 확인합니다. 이전 버전의 Firefox, Firefox Developer Edition 및 Nightly, Zen이나 LibreWolf처럼 Firefox를 기반으로 만든 브라우저, 그 밖의 브라우저, Chrome, Edge, Brave의 베타 및 미리보기 버전, Safari에서 Dock에 추가한 웹 앱은 확인하지 않습니다. 이 중 하나를 내 저널에서 제외하려면 제외한 앱에 추가하세요. 탭이나 페이지를 전환하면 solstone 앱은 확인하는 동안 잠시 화면을 받지 않으며, 제외한 웹사이트의 페이지이면 몇 초 동안 받지 않습니다. Chrome, Edge, Brave 또는 Firefox 창에 두 페이지가 나란히 표시되는 동안에는 어떤 웹사이트가 표시되는지 solstone이 알 수 없습니다. 그래서 잠시 후 그 브라우저는 창에 다시 한 페이지만 표시될 때까지 solstone 앱이 화면에서 받는 내용에서 제외됩니다. Firefox는 기본 메뉴, Firefox 패널, 탭 미리보기, 라이브러리 또는 AI 챗봇 사이드바가 열려 있는 동안에도 solstone 앱이 화면에서 받는 내용에서 제외됩니다. 다른 웹사이트의 페이지 안에 표시된 웹사이트는 인식하지 못합니다. Chrome, Edge 또는 Brave의 측면 패널이나 사이드바, 그리고 Firefox의 확장 기능 사이드바에 열린 웹사이트도 인식하지 못합니다. 제외한 웹사이트의 탭 제목은 브라우저의 탭 막대에 여전히 보일 수 있습니다. 최소화한 브라우저 창의 이미지도 Dock에 여전히 보일 수 있습니다. 창 제목은 그대로인 채 내용이 바뀌는 페이지나 0.5초 미만 동안 열린 페이지는 놓칠 수 있으며, Chrome, Edge 또는 Brave에서는 페이지를 떠난 뒤에도 몇 초 동안 그 페이지의 이미지가 화면에 남아 내 저널에 들어갈 수 있습니다. solstone 확장 프로그램도 이 목록을 사용합니다. Safari에서는 이 앱에 함께 들어 있는 확장 프로그램이, 다른 브라우저에서는 0.5.0 버전 이상의 확장 프로그램이 사용합니다. 확장 프로그램에서 제외한 웹사이트는 여기에 표시되며, 거기에서 제외를 해제하면 이 목록에서도 빠집니다. 그러면 그 웹사이트를 표시하는 Safari, Chrome, Edge, Brave, Firefox 창이 화면과 활동에서 다시 내 저널에 들어갑니다. 이전 버전의 확장 프로그램을 사용한다면 확장 프로그램에서도 그 사이트를 제외하세요. 제외한 웹사이트가 하나라도 있는 동안에는 Safari의 화면 속 화면과, macOS 자체 플레이어를 사용하는 다른 앱의 화면 속 화면이 solstone 앱이 화면에서 받는 내용에서 제외됩니다. Chrome, Edge 또는 Brave의 화면 속 화면은 그 브라우저의 창으로 간주합니다. 제외한 웹사이트의 내용이 거기에 표시되는 동안 그 브라우저는 solstone 앱이 화면에서 받는 내용에서 제외됩니다. Firefox의 화면 속 화면이 열려 있는 동안에는 무엇이 표시되든 Firefox는 solstone 앱이 화면에서 받는 내용에서 제외됩니다.

macos.uicopy.checkingfor = { $value0 } 권한{ $slot0 }확인 중…

macos.uicopy.chrome = Chrome

macos.uicopy.computersound = 컴퓨터 소리

macos.uicopy.copythefulllinkfromyourchatandopenitagain = 채팅에서 전체 링크를 복사한 다음 다시 여세요.

macos.uicopy.edge = Edge

macos.uicopy.firefox = Firefox

macos.uicopy.leftoutofscreen = { $value0 }:{ $slot0 }화면에서 제외됨 →

macos.uicopy.microphonepermissionnotgrantedscreenandcomput = 마이크 권한이 허용되지 않았습니다. 화면과 컴퓨터 소리는 마이크 없이도 실행할 수 있습니다.

macos.uicopy.microphonescreenandcomputersound = 마이크, 화면, 컴퓨터 소리

macos.uicopy.microphoneunavailablescreenandcomputersoundar = 마이크를 사용할 수 없습니다. 화면과 컴퓨터 소리는 실행 중입니다.

macos.uicopy.notconnectedyet = 아직 연결되지 않음

macos.uicopy.privatewindowsunchecked = solstone이 { $value0 }의 시크릿 창을 확인할 수 없으므로, 그 시크릿 창은 내 저널에 들어갑니다.

macos.uicopy.safariisleftoutofwhatthesolstoneapptakesinfro = Safari는 solstone 앱이 화면에서 받는 내용에서 제외되어 있습니다

macos.uicopy.safarileftoutofscreen = Safari: 화면에서 제외됨 →

macos.uicopy.screenandaudiocouldntstartcheckpermissionsins = 화면과 오디오를 시작하지 못했습니다. 설정에서 권한을 확인한 다음 다시 시도하세요.

macos.uicopy.screenandaudiostoppedandcouldntstartagainonth = 화면과 오디오가 중지되었으며, 저절로 다시 시작하지 못했습니다.

macos.uicopy.screenandcomputersoundunavailablemicrophoneis = 화면과 컴퓨터 소리를 사용할 수 없습니다. 마이크는 실행 중입니다.

macos.uicopy.solstonecantreadpageaddressesinrightnowsostay = 지금은 solstone이{ $slot0 }{ $value0 }의{ $slot1 }페이지 주소를 읽을 수 없으므로, 읽을 수 있을 때까지{ $slot2 }{ $value1 } 브라우저는{ $slot3 }solstone이 화면에서 받는 내용에서 제외됩니다.

macos.uicopy.thingsneedattention.plural = { $count ->
   *[other] 확인 필요한 항목 { $count }건
}

macos.uicopy.thisjournallinkisntvalid = 올바르지 않은 저널 링크입니다.

macos.uicopy.tochecksolstonereadstheaddressofthepageeachsa = 확인을 위해 solstone은{ $slot0 }{ $value0 } 권한으로 Safari, Chrome, Edge, Brave, Firefox의 각 창에 표시된 페이지의 주소를 읽고, 이 mac에서 이 목록과 비교합니다. 브라우저 주소를 끄지 않으면 그 주소는 활동에 들어갑니다. Firefox에서 이 주소를 읽으면 Firefox 자체의 접근성 지원이 켜집니다. 그러면 메모리를 조금 더 사용하며, Firefox를 종료할 때까지 켜져 있습니다.

macos.uicopy.toleavewebsitesoutsolstoneneedssoitcanreadwhi = 웹사이트를 제외하려면 solstone에{ $slot0 }{ $value0 } 권한이 필요합니다. 그래야 Safari, Chrome, Edge, Brave, Firefox의 각 창에 어떤 웹사이트가 표시되는지 읽을 수 있습니다. 권한을 허용하면 활동도 브라우저 주소를 내 저널에 추가하며, 제외한 웹사이트의 주소는 추가하지 않습니다. 주소는 활동에서 끌 수 있습니다.

macos.uicopy.turnedoffinsafari = Safari에서 꺼짐

macos.uicopy.untilitsallowedthesewebsitesarentkeptoutofyou = 권한을 허용할 때까지 이 웹사이트들은 내 저널에서 제외되지 않습니다.

macos.uicopy.websitesunchecked = solstone은 { $value0 }에 제외한 웹사이트가 열려 있는지 확인할 수 없으므로, 거기에서 연 웹사이트는 제외한 것이라도 내 저널에 들어갑니다.

macos.uicopy.whileawebsiteyouleaveoutshowsinanysafarichrom = 제외한 웹사이트가 화면에 있는 Safari, Chrome, Edge, Brave 또는 Firefox 창(Firefox는 162 버전부터) 하나에라도 표시되는 동안에는, 그 창이 다른 창 뒤에 있더라도 그 브라우저는 solstone 앱이 화면에서 받는 내용에서 제외되며, 웹사이트의 제목과 주소는 활동에 들어가지 않습니다. 화면의 나머지 부분은 계속 내 저널에 들어갑니다. bank.com을 제외하면 login.bank.com도 제외됩니다.

macos.uicopy.withactivitycanaddbrowseraddressestoyourjourn = { $value0 } 권한이 있으면{ $slot0 }활동이 브라우저 주소를 내 저널에 추가할 수 있고, 화면 기록을 사용할 수 없을 때는 창 제목도 추가할 수 있습니다. 제외한 웹사이트가 있는지 브라우저를 확인할 때는 이 설정이 켜져 있든 꺼져 있든 같은 권한을 사용합니다.

macos.unknownjournalnotice.relink = 다시 페어링

macos.updatecontroller.theupdatercouldntstart = 업데이트 프로그램을 시작하지 못했습니다.

macos.updatecontroller.theupdatesystemcouldntbeprepared = 업데이트 시스템을 준비하지 못했습니다.

macos.updates.adownloadisalreadyinprogress = 다운로드가 이미 진행 중입니다

macos.updates.adownloadisfinishingup = 다운로드를 마무리하는 중입니다

macos.updates.aninstallhandoffisalreadyinprogress = 설치 프로그램에 이미 넘겨주는 중입니다

macos.updates.anupdateneedsachoicefirst = 먼저 업데이트에 대한 선택이 필요합니다

macos.updates.automaticchecksareoffyoucanstill = 자동 확인이 꺼져 있습니다. 여전히 직접 확인할 수 있습니다.

macos.updates.checkingforupdates = 업데이트 확인 중

macos.updates.chooseupdatesinthejournalapps = 저널 앱의 사이드바에서 업데이트를 선택하세요.

macos.updates.debugreleasenotes130 = ### 추가됨{ $ws }- 이제 화면 분석을 전부 내 Apple Silicon Mac에서 실행할 수 있습니다. 설정에서 기기 내 옵션을 선택하면 그 작업이 로컬에서 실행되며, 해당 화면 이미지에 관한 것은 클라우드 제공업체로 전혀 전송되지 않습니다. 직접 켜야 사용할 수 있고, 지금은 비전만 지원하며, 메모리가 16 GB 이상인 Mac이 필요합니다. 처음 켤 때 모델을 한 번 다운로드합니다.{ $ws }- 이제 메뉴 막대가 내 저널에 확인이 필요할 때 알려 주고, 다시 시작하거나 초기 설정을 할 수 있도록 설정을 엽니다.{ $ws }- 이제 따로 설치하는 것 없이 Anthropic 또는 OpenAI 계정으로 solstone을 사용할 수 있습니다. 설정에서 제공업체를 켜고 키를 붙여 넣으면 solstone이 필요한 것을 스스로 설치합니다.{ $ws2 }### 변경됨{ $ws }- 타임라인 화면을 다시 만들었습니다. 어떤 창 너비에도 맞고, 각 항목이 온 곳을 그 날짜로 가는 링크와 함께 표시하며, 새 날짜가 정리되면 그 자리에서 새로 고쳐집니다.{ $ws }- 긴 할 일 목록이 더 빨리 열립니다. 이제 solstone은 처음부터 전체 목록을 표시하지 않고, 중요한 항목만 담은 첫 화면과 "더 보기" 버튼을 표시합니다.{ $ws }- 휴대전화 페어링이 더 안정적이며, 메뉴의 일시 중지 상태가 이제 "일시 중지됨 - 8분 남음"으로 표시되어 solstone이 재개될 때까지 남은 시간을 분명히 알 수 있습니다.{ $ws2 }### 수정됨{ $ws }- 내 저널에서 재생되지 않던 동영상과 오디오가 이제 제대로 재생되며, 여전히 재생할 수 없는 드문 파일에는 더 명확한 메시지가 표시됩니다.{ $ws }- 말이 빽빽하게 이어지는 부분에서 전사가 완전히 실패할 수 있었습니다. 이제 스스로 복구되며, 실패한 구간은 알림 없이 사라지지 않고 표시됩니다.{ $ws }- 처음 시작할 때 페이지가 가끔 불러오는 중에 멈췄고, 1.2.1에서 일시 중지 및 오류 메뉴 막대 아이콘의 해가 사라졌습니다. 두 문제 모두 해결했으며, 내부 안정성도 개선했습니다.

macos.updates.debugstate = 디버그 상태

macos.updates.deferredwillcontinueafterjournalsetup = 나중으로 미루었으며, 저널 초기 설정이 끝나면 계속됩니다.

macos.updates.deferredwillcontinueafteryourjournalis = 나중으로 미루었으며, 내 저널이 준비되면 계속됩니다.

macos.updates.downloadcomplete = 다운로드 완료, { $finalizingsuffix }.

macos.updates.downloaded = { $received } 다운로드됨.

macos.updates.downloading = { $version } 다운로드 중

macos.updates.downloadinganupdateinthebackground = 백그라운드에서 업데이트 다운로드 중…

macos.updates.downloadinginthebackground = 백그라운드에서 { $version } 다운로드 중…

macos.updates.enableautomaticchecks = 자동 확인 켜기

macos.updates.finalizing = 마무리 중

macos.updates.finishingupinthebackground = 백그라운드에서 { $version } 마무리 중…

macos.updates.finishingupinthebackground2 = 백그라운드에서 마무리 중…

macos.updates.installandrestart = 설치 후 { $value } 다시 시작

macos.updates.installing = { $version } 설치 중

macos.updates.ishandingofftotheinstaller = { $value } 앱이 설치 프로그램에 작업을 넘겨주고 있습니다.

macos.updates.isreadytodownload = { $value } { $version } 버전을 다운로드할 준비가 되었습니다.

macos.updates.isreadywhenyouare = { $value } { $version } 버전이 준비되어 원할 때 설치할 수 있습니다

macos.updates.itllbeappliedthenexttime = 다음에 { $value } 앱을 종료했다가 다시 열면 적용됩니다.

macos.updates.journalupdatehelp = 저널 업데이트 도움말

macos.updates.lastchecked = 마지막 확인: { $relative }

macos.updates.lastcheckedcheckfailed = 마지막 확인: { $relative } · 확인 실패

macos.updates.lastcheckednoupdatefound = 마지막 확인: { $relative } · 업데이트 없음

macos.updates.lastcheckedversionfound = 마지막 확인: { $relative } · { $version } 버전 찾음

macos.updates.lastcheckedversionreadytoinstall = 마지막 확인: { $relative } · { $version } 버전 설치 준비됨

macos.updates.launcherror = 이 저널의 저널 앱을 열지 못했습니다. 저널 업데이트 도움말을 따르세요.

macos.updates.launcherror2 = 저널 앱을 열지 못했습니다. 저널 업데이트 도움말을 따르세요.

macos.updates.lookingforthelatestversionnow = 지금 최신 버전을 찾고 있습니다.

macos.updates.nousagedataiseversentupdate = 업데이트를 확인할 때는 updates.solstone.app에서 서명된 업데이트 파일을 가져오며, 웹사이트를 방문할 때와 같은 일반적인 서버 로그가 남습니다. 사용 데이터는 전송되지 않습니다.

macos.updates.ofdownloaded = { $total } 중 { $received } 다운로드됨.

macos.updates.pairedjournal = 페어링된 저널 버전: { $value }

macos.updates.preparingthedownloadedupdate = 다운로드한 업데이트를 준비하는 중

macos.updates.readytoinstall = { $version } 설치 준비됨

macos.updates.readytoinstallv = v{ $version } 설치 준비됨

macos.updates.restarttoinstall = { $value } 앱을 다시 시작하여 설치

macos.updates.retrying = 다시 시도 중…

macos.updates.solstoneandyourjournalupdateseparatelytheir = solstone과 내 저널은 따로 업데이트됩니다. 버전 번호가 서로 다를 수 있습니다.

macos.updates.theupdateisdownloadedandreadywhen = 업데이트가 다운로드되어 원할 때 설치할 수 있습니다. { $restartexplanation }

macos.updates.theupdateisdownloadedandwillinstall = 업데이트가 다운로드되었으며, { $value } 앱이 다시 실행될 때 설치됩니다. { $restartexplanation }

macos.updates.thisbuildcantcheckforupdates = 이 빌드는 스스로 업데이트를 확인할 수 없습니다. { $host }에서 최신 버전을 다운로드하세요.

macos.updates.updatechecksarentrunningrightnow = 지금은 업데이트 확인이 실행되고 있지 않습니다

macos.updates.updatesareunavailableinthisbuild = 이 빌드에서는 업데이트를 사용할 수 없습니다

macos.updates.updatesunavailable = 업데이트를 사용할 수 없음

macos.updates.updateyourjournalonthecomputerthat = 내 저널이 실행되는 컴퓨터에서 저널을 업데이트하세요.

macos.updates.versionisavailable = { $version } 버전을 사용할 수 있습니다

macos.updates.waitingfortheupdatertofinish = 업데이트 프로그램이 끝나기를 기다리는 중

macos.updates.wecouldntcheckrightnow = 지금은 확인하지 못했습니다.

macos.updates.wecouldntcheckrightnowversion = 지금은 확인하지 못했습니다. 앞서 { $version } 버전을 찾았습니다.

macos.updates.willletyouknowwhentheupdate = 업데이트를 설치할 준비가 되면 { $value } 앱에서 알립니다.

macos.updatescopy.anupdatehasbeenreadyforafewdaysrestarttheappn = 며칠 전부터 업데이트가 준비되어 있습니다. 지금{ $slot0 }{ $value0 }{ $slot1 }앱을 다시 시작하여 설치하거나, "나중에"를 선택하세요.{ $slot2 }{ $value1 }

macos.updatescopy.deferredupdate = 나중으로 미룬 업데이트

macos.updatescopy.deferredupdate2 = 나중으로 미룬 업데이트{ $slot0 }{ $value0 }

macos.updatescopy.intakewillpausewhilethesolstoneapprestarts = solstone 앱이 다시 시작되는 동안 수신이 일시 중지됩니다.

macos.updatescopy.iswaitingtoinstall = { $value0 }{ $slot0 }{ $value1 }{ $slot1 }설치 대기 중

macos.updatescopy.journalunavailablewhileapprestarts = { $name } 앱이 다시 시작되는 동안 내 저널을 사용할 수 없습니다.

macos.updatescopy.later = 나중에

macos.version.journalunknown = 저널 버전을 알 수 없음

macos.version.lastknown = { $version }(마지막으로 확인됨)

macos.version.unknown = 알 수 없음

macos.screenshot.tileprogress = { $count ->
   *[other] { $total }장 중 { $done }장 처리 완료
}

macos.glow.guide.desktop.body.micdenied = 마이크 접근이 꺼져 있어 glow가 입력 모드로 열립니다. 입력하는 내용은 곧바로 내 저널에 들어갑니다.

macos.settingsview.protectedvideoneedsscreenrecording = 지금은 solstone이 Apple TV 앱과 Prime Video 앱에 대해서만 일시 중지합니다. 스트리밍 웹사이트와 아래에 추가하는 이름에 대해서도 일시 중지하려면, 창 제목을 읽을 수 있도록 화면 기록 권한이 필요합니다. 권한을 허용해도 화면을 받기 시작하지는 않습니다.
