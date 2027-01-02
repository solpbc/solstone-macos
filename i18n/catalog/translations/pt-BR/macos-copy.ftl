macos.accessibility.downloadaction = { $name } { $action }

macos.accessibility.downloadrow = { $name }, { $detail }

macos.accessibility.privatewindowskept = janelas privadas no Safari, no Chrome, no Edge e no Brave ficam de fora do seu diário

macos.accessibility.privatewindowsnotworking = a verificação do Safari, do Chrome, do Edge e do Brave não está funcionando, então as janelas privadas deles chegam ao seu diário

macos.accessibility.removeitem = remover { $name }

macos.addmore.import.browseall = ver todos os importadores no seu diário

macos.addmore.import.browseall.sub = diários, notas, conversas de IA, blogs, treinos e corpo, calendário e áudio

macos.addmore.import.fallback = abra o seu diário para ver os importadores guiados de outros apps.

macos.addmore.import.file.sub = PDFs, áudio, imagens, notas ou exportações de apps

macos.addmore.import.file.title = importar um arquivo deste mac

macos.addmore.import.includes = inclui { $name }

macos.addmore.journal.fallback = gerencie o e-mail e outras sincronizações direto no seu diário.

macos.addmore.journal.loading = carregando fontes do diário…

macos.addmore.journal.notready = termine de conectar este mac em "seu diário" para adicionar sincronizações do diário.

macos.addmore.journal.opensources = abrir fontes no seu diário

macos.addmore.journal.unpaired = e-mail, conversas com IA e importações de outros apps precisam de um diário.

macos.addmore.local.audio = som dos seus microfones e som do computador

macos.addmore.local.browsers = páginas que você visita em sites que você permite

macos.addmore.local.claudecode = o que você digitou no Claude Code, a resposta anterior e a última resposta de cada sessão

macos.addmore.local.codex = o que você digitou no Codex, a resposta anterior e a última resposta de cada sessão

macos.addmore.local.folders = documentos, notas, transcrições e imagens nas pastas escolhidas

macos.addmore.local.obsidian = notas em Markdown de um cofre neste mac

macos.addmore.local.photos = fotos que seu diário escolhe na sua biblioteca de fotos

macos.addmore.local.screen = o que está na sua tela e a atividade na tela

macos.addmore.local.screenshots = capturas de tela salvas neste mac

macos.addmore.local.terminal = suas sessões do tmux

macos.addmore.needsjournal = precisa de um diário

macos.addmore.opensinjournal = abre no seu diário

macos.addmore.other.usedon = em uso em { $devices }

macos.addmore.search.a11y = buscar fontes, apps ou formatos

macos.addmore.search.clear = limpar a busca

macos.addmore.search.empty = nenhuma fonte correspondente

macos.addmore.search.emptydetail = tente outro nome de app ou formato.

macos.addmore.search.placeholder = buscar fontes, apps ou formatos

macos.addmore.section.import = importar de outro app

macos.addmore.section.journal = conectar ao seu diário

macos.addmore.section.otherdevices = disponíveis nos seus outros dispositivos

macos.addmore.section.thismac = neste mac

macos.addmore.setup = configurar

macos.appplacementrepair.installandreopen = instalar e reabrir

macos.appplacementrepair.installsolstoneinapplications = instalar o solstone em Aplicativos

macos.appplacementrepair.movesolstoneapptoapplicationsinfinderthenopen = mova o solstone.app para Aplicativos no Finder e abra-o lá.

macos.appplacementrepair.openapplications = abrir Aplicativos

macos.appplacementrepair.solstonecouldntmoveitself = o solstone não conseguiu se mover

macos.appplacementrepair.solstoneisrunningfromalocationitmightnotfinda = o solstone está em execução a partir de um local que talvez ele não encontre de novo na próxima abertura, então o macOS pode não lembrar a permissão de gravação da tela. instale o solstone em Aplicativos, um local confiável, e ele reabre.

macos.audio.recovered = { $count ->
    [one] { $names } parou mais cedo e voltou. parte deste segmento pode estar faltando.
    [many] { $names } pararam mais cedo e voltaram. parte deste segmento pode estar faltando.
   *[other] { $names } pararam mais cedo e voltaram. parte deste segmento pode estar faltando.
}

macos.audio.recovering = { $count ->
    [one] { $names } não está chegando agora. o app solstone tenta de novo por conta própria.
    [many] { $names } não estão chegando agora. o app solstone tenta de novo por conta própria.
   *[other] { $names } não estão chegando agora. o app solstone tenta de novo por conta própria.
}

macos.browser.held = retido

macos.browser.hoursago = { $count ->
    [one] há { $count } hora
    [many] há { $count } de horas
   *[other] há { $count } horas
}

macos.browser.leftoutspoken = { $count ->
    [one] { $names } fica de fora do que o app solstone recebe da sua tela
    [many] { $names } ficam de fora do que o app solstone recebe da sua tela
   *[other] { $names } ficam de fora do que o app solstone recebe da sua tela
}

macos.browser.yesterday = ontem

macos.capture.alldisplays = todas as telas desconectadas

macos.capture.audiooutput = Não foi possível criar a saída de áudio

macos.capture.directory = Não foi possível criar o diretório do segmento: { $error }

macos.capture.filter = SCContentFilter ausente para a tela { $display }

macos.capture.finishedaudio = este segmento terminou de aceitar áudio.

macos.capture.newsegment = Não foi possível iniciar o novo segmento: { $error }

macos.capture.nodisplays = Nenhuma tela disponível para a recepção

macos.capture.notinitialized = Gerenciador de recepção não inicializado

macos.capture.resume = Não foi possível retomar após { $trigger }: { $error }

macos.capture.resumepausedeadline = fim da pausa

macos.capture.resumeprotectedvideocleared = fim do vídeo protegido

macos.capture.resumerecovery = recuperação

macos.capture.resumeunlock = desbloqueio

macos.capture.resumeuser = ação manual

macos.capture.resumewake = saída do repouso

macos.capture.rotationtimeout = A rotação do segmento excedeu o tempo limite

macos.capture.screenshot = Não foi possível criar o módulo de capturas de tela da tela { $display }

macos.connection.samemac = conectado ao seu diário neste mac

macos.connection.throughjournal = a sincronização pode conectar pelo seu diário

macos.copy.accessibilitycaution = não foi possível copiar os diagnósticos

macos.copy.accessibilityexplanation = microfone

macos.copy.addto = adicionar ao { $browser }

macos.copy.audiosourcemicrophone = um microfone

macos.copy.browsers = navegadores · { $brands }

macos.copy.connectednowlastpage = conectado agora · última página { $relative }

macos.copy.connectedto = conectado a { $mark }

macos.copy.couldntopenthestorepagein = não foi possível abrir a página da loja no { $browser }.

macos.copy.couldntrepair = não foi possível reparar: { $reason }

macos.copy.createjournalonthismac = criar um diário novo neste mac

macos.copy.descriptionparagraph1 = copiar diagnósticos

macos.copy.diagnosticsbrowsersetuplabel = configuração do navegador

macos.copy.diagnosticsbrowsersseenlabel = navegadores vistos

macos.copy.error = erro: { $message } →

macos.copy.errorinvalidaddress = digite um endereço de site, como bank.com.

macos.copy.errorlimitreached = você pode deixar de fora até 200 sites.

macos.copy.errorloginitem = o seu mac não alterou "abrir ao entrar". use o interruptor para tentar novamente.

macos.copy.errorsaveconfig = não foi possível salvar essa alteração. tente novamente.

macos.copy.input = entrada { $number }, { $label }

macos.copy.input2 = entrada { $number }

macos.copy.journaladdressestriedlabel = endereços tentados

macos.copy.journalappdownload = baixar o app do diário

macos.copy.journalconnectedthroughlabel = conectado por

macos.copy.journalconnectedthroughrelay = o retransmissor

macos.copy.journalmarkconfirmaction = confirmar a marca do seu diário

macos.copy.journalmarkconfirmedline = este é o seu diário

macos.copy.journalmarkconfirmsubtext = o seu diário mostra esta mesma marca na página de rede. ela deve coincidir exatamente.

macos.copy.journalmarkheld = aguardando você confirmar a marca do seu diário

macos.copy.journalmarkheldcaption = nada do que aguarda entra no seu diário até você fazer isso.

macos.copy.journalmarkmismatchbody = ativar o microfone

macos.copy.journalmarkmismatchfreshlink = obter um link novo

macos.copy.journalmarkmismatchsupport = enviar e-mail para support@solstone.app

macos.copy.journalmarkmismatchtitle = o microfone fica desativado até você ativar. o que você ativa entra no seu diário.

macos.copy.journalmarkunverifiedbody = não foi possível salvar o progresso da configuração inicial.

macos.copy.journalmodeanothermachinelabel = outro dispositivo

macos.copy.journalmodethismaclabel = este mac

macos.copy.journalwindowerror = o seu diário não conseguiu carregar

macos.copy.lastpage = última página { $relative }

macos.copy.lastseen = visto pela última vez { $relative }

macos.copy.limitsdisclosure = diagnósticos copiados para a área de transferência

macos.copy.linkingagaintakesapairinglinkget = vincular de novo exige um link de pareamento. pegue um na página de rede do seu diário e cole abaixo.

macos.copy.menubara11yawaitingmarkconfirmation = solstone · confirmar a marca do seu diário

macos.copy.menubara11yerror = solstone · erro

macos.copy.menubara11yjournalsetupneeded = solstone · falta configurar o diário

macos.copy.menubara11yneedsattention = solstone · precisa de atenção

macos.copy.menubara11yobservingconnected = solstone · ativado, conectado

macos.copy.menubara11yobservingsavedlocally = solstone · ativado, salvo localmente

macos.copy.menubara11yobservingsyncpaused = solstone · ativado, sincronização em pausa

macos.copy.menubara11ypaused = solstone · em pausa

macos.copy.menubara11ypermissionsneeded = solstone · permissões necessárias

macos.copy.menubara11ystarting = solstone · iniciando

macos.copy.menubara11ywaitingforjournal = solstone · aguardando o diário

macos.copy.menubarawaitingmarkconfirmation = ativado · confirmar a marca do seu diário →

macos.copy.menubarbrowsersnoneyet = navegadores · nenhum ainda

macos.copy.menubarbrowserspaused = navegadores · solstone em pausa

macos.copy.menubarlocalonlysetupjournal = ativado · configurar o seu diário →

macos.copy.menubarnosourceopensettings = aguardando uma permissão · abrir permissões →

macos.copy.menubarobservationwedgeopensettings = precisa de atenção · abrir configurações →

macos.copy.menubarobservingconnected = ativado, conectado

macos.copy.menubarobservingofflinesavedlocally = ativado, offline (salvo localmente) →

macos.copy.menubarsourcesoffopensettings = todas as fontes estão desativadas · abrir fontes →

macos.copy.menubarsourcesoffopensettings2 = as duas fontes estão desativadas · abrir fontes →

macos.copy.menubarsyncpaused = ativado, sincronização em pausa

macos.copy.microphonealwayscallmode = na opção "sempre", este fone fica no modo de chamada, então tudo o que você ouve por ele soa como uma ligação.

macos.copy.microphoneinputschanged = as entradas desta interface mudaram. escolha uma entrada para o seu diário.

macos.copy.microphonelayoutunavailable = não foi possível ler as entradas desta interface.

macos.copy.microphonemodehelp = um fone bluetooth fica com o som pior enquanto o microfone dele está aberto, então, por padrão, ele só entra no seu diário enquanto outro app, como um app de ligação, já o estiver usando.

macos.copy.microphonemodewheninuse = quando outro app o usa

macos.copy.microphoneneedschoice = esta interface tem mais de duas entradas. escolha uma entrada para o seu diário.

macos.copy.microphonesemptyaccessdescription = verifique o acesso ao microfone nas permissões.

macos.copy.microphonesemptyconnectdescription = conecte um microfone. se for bluetooth, verifique se ele está conectado nos Ajustes do Sistema.

macos.copy.microphonesemptyopenpermissions = abrir permissões

macos.copy.microphonesemptyopensound = abrir configurações de som

macos.copy.microphonesemptytitle = nenhum microfone disponível

macos.copy.microphoneslistcaption = todo microfone ativado entra no seu diário.

macos.copy.on = ativado · { $host }

macos.copy.pairingdisconnectconfirm = desconectar este mac do seu diário? o seu diário mantém tudo. você pode parear de novo quando quiser.

macos.copy.pairingsavefailed = o pareamento funcionou, mas este mac não conseguiu salvá-lo. tente novamente.

macos.copy.permissionsopenaction = abrir permissões →

macos.copy.profiles.native = { $value0 }{ $slot0 }·{ $slot1 }{ $value1 }{ $slot2 }perfis

macos.copy.samemachinelinkalreadylinked = já vinculado ao seu diário neste mac.

macos.copy.samemachinelinkcredentialsunavailable = este mac não conseguiu ler a conexão salva, então ainda não pode vincular. tente novamente ou reinicie o solstone.

macos.copy.samemachinelinkotherjournal = este mac já está pareado com um diário em outro dispositivo.

macos.copy.samemachinelinkrefused = o seu diário neste mac não aceitou a solicitação de vínculo. tente novamente ou cole abaixo um link de pareamento da página de rede do seu diário.

macos.copy.samemachinelinkunexpected = o seu diário neste mac devolveu algo que o app solstone não conseguiu usar. tente novamente ou cole abaixo um link de pareamento da página de rede do seu diário.

macos.copy.samemachinelinkunfinished = o vínculo não terminou. tente novamente.

macos.copy.samemachinelinkunreachable = não foi possível conectar ao seu diário neste mac. confira se o app do diário está aberto e tente novamente.

macos.copy.screenintakecouldnotstart = uma tela não conseguiu iniciar. abra as configurações.

macos.copy.screenintakestopped = uma tela não está chegando. abra as configurações.

macos.copy.settingsattentionjournal = falta configurar o diário

macos.copy.settingsattentionpermissions = permissões necessárias

macos.copy.settingsattentionprivatewindows = não é possível verificar as janelas privadas no Safari, no Chrome, no Edge e no Brave

macos.copy.settingsattentionupdateavailable = atualização disponível

macos.copy.settingsattentionupdatecheckfailed = falha ao buscar atualizações

macos.copy.settingsdiagnosticsappversion = versão do app

macos.copy.settingsdiagnosticscheckedat = verificado em

macos.copy.settingsdiagnosticshide = ocultar diagnósticos

macos.copy.settingsdiagnosticsingestreason = recepção do diário

macos.copy.settingsdiagnosticsingestroute = endereço de recepção do diário

macos.copy.settingsdiagnosticsintro = um resumo curto para diagnóstico.

macos.copy.settingsdiagnosticsjournallink = link do diário

macos.copy.settingsdiagnosticslastjournalconnection = última conexão do diário

macos.copy.settingsdiagnosticsnoconnection = ainda sem conexão

macos.copy.settingsdiagnosticsnolinkrefusals = nada recusado nem encerrado antes do fim

macos.copy.settingsdiagnosticsnorecentcodes = nenhum código de estado recente

macos.copy.settingsdiagnosticsrecentstatecodes = códigos de estado recentes

macos.copy.settingsdiagnosticsshow = mostrar diagnósticos

macos.copy.settingslastdeliverylabel = última adição ao seu diário

macos.copy.settingslastdeliverynever = nada adicionado ainda

macos.copy.settingslocaljournalfoundexisting = um diário existente encontrado neste mac

macos.copy.settingslocaljournalinstallexisting = instalar o app do diário para colocá-lo online de novo

macos.copy.settingslocaljournalopenexisting = abrir o app do diário para colocá-lo online de novo

macos.copy.settingslogexportaction = mostrar registros recentes

macos.copy.settingslogexportempty = nenhum registro nas últimas 24 horas

macos.copy.settingslogexportfailed = não foi possível ler os registros recentes

macos.copy.settingslogexportintro = leia os registros do solstone neste mac de até 24 horas atrás. salve uma cópia se quiser.

macos.copy.settingslogexportpartial = não foi possível ler alguns registros

macos.copy.settingslogexportpreviewsubset = mostrando as %d mais recentes de %d entradas. salvar grava todas.

macos.copy.settingslogexportworking = lendo registros recentes…

macos.copy.settingslogexportwritefailed = não foi possível salvar a cópia

macos.copy.settingsnextcheckstatus = próximo: verificar o estado →

macos.copy.settingsnextconnectjournal = próximo: conectar o seu diário →

macos.copy.settingsnextgrantpermissions = próximo: permitir o acesso →

macos.copy.settingsobservationattention = precisa da sua atenção

macos.copy.settingsobservationerror = algo está quebrado

macos.copy.settingsobservationnojournal = ativado · sem diário

macos.copy.settingsobservationnotreaching = ativado · não chega ao seu diário

macos.copy.settingsobservationobserving = ativado · chega ao seu diário

macos.copy.settingsobservationprotectedvideo = em pausa por vídeo protegido

macos.copy.settingsobservationsavedlocally = ativado · salvo neste mac, não chega ao seu diário agora

macos.copy.settingspermissionscheckstatus = verificar o estado →

macos.copy.settingspermissionsenablemicrophone = ativar o microfone

macos.copy.settingspermissionsenablescreenrecording = ativar a gravação da tela →

macos.copy.settingspermissionslivenotrunning = permitido, desativado agora

macos.copy.settingspermissionsliveoffhint = desativado nas fontes.

macos.copy.settingspermissionsliveonhint = você pode pausar tudo quando quiser.

macos.copy.settingspermissionslivepausedactivityhint = enquanto este app está em pausa, só a atividade na tela entra no seu diário.

macos.copy.settingspermissionslivepausedhint = nada de novo deste app entra no seu diário enquanto ele está em pausa.

macos.copy.settingspermissionsmicdenied = o acesso ao microfone está desativado. se você não viu ou recusou a solicitação de permissão, ative o solstone nos Ajustes do Sistema.

macos.copy.settingspermissionsmicrestricted = o acesso ao microfone está restrito por este mac.

macos.copy.settingspermissionsmicrophonebreadcrumb = Ajustes do Sistema › Privacidade e Segurança › Microfone

macos.copy.settingspermissionsopensystemsettings = abrir Ajustes do Sistema →

macos.copy.settingspermissionsscreenexplainer = permita o acesso para que o que você compartilha possa entrar no seu diário.

macos.copy.settingspermissionsscreenrecordingbreadcrumb = Ajustes do Sistema › Privacidade e Segurança › Gravação do Áudio do Sistema e da Tela

macos.copy.settingspermissionsscreenrecordingresethint = se o solstone já está em Aplicativos mas não aparece em Gravação do Áudio do Sistema e da Tela, remova qualquer entrada antiga do solstone e tente ativar a gravação da tela de novo.

macos.copy.settingspermissionsscreenreopen = já ativou? reabra o solstone

macos.copy.settingspermissionsscreenwaiting = aguardando você ativar o solstone nos Ajustes do Sistema…

macos.copy.settingsprereqpermissions = você também precisa permitir o acesso →

macos.copy.settingssetupgrouptitle = verificar minha configuração

macos.copy.settingssetupjournalappaction = abrir configurações do diário →

macos.copy.settingssetupjournalapplabel = app do diário

macos.copy.settingssetupjournalappneedsattention = não instalado

macos.copy.settingssetupjournallinkaction = conectar o seu diário →

macos.copy.settingssetupjournallinkneedsattention = não vinculado

macos.copy.settingssetupscreenrecordingaction = permitir o acesso →

macos.copy.settingssetupscreenrecordinglabel = gravação da tela

macos.copy.settingssetupsharedcouldnotcheck = não foi possível verificar

macos.copy.settingssetupsharednotgranted = não permitido

macos.copy.settingssetupsharednotrequired = não é necessário neste mac

macos.copy.settingssetupsolappaction = abrir Aplicativos →

macos.copy.settingssetupsolapplabel = app solstone

macos.copy.settingssetupsolappneedsattention = precisa ser movido

macos.copy.settingssetupsolappready = em Aplicativos

macos.copy.settingssetupverdictready = sua configuração está pronta

macos.copy.settingssetupverdictunavailable = algumas verificações da configuração estão indisponíveis

macos.copy.settingstryagaininflight = tentando novamente…

macos.copy.setupacknowledgementfailed = o seu diário não recebeu a resposta. tente novamente.

macos.copy.setupconnectedexplanation = o app solstone neste mac e o seu diário estão conectados. o que você ativa entra no seu diário.

macos.copy.setupconnectjournalchoice = conectar a um diário que você já tem

macos.copy.setupconnecttoyourjournal = conectar ao seu diário

macos.copy.setupcouldntfinish = não foi possível terminar a configuração inicial. tente novamente.

macos.copy.setupcouldntinstalljournalapp = não foi possível instalar o app do diário em Aplicativos. baixe-o, arraste-o para Aplicativos e digite o nome e a senha de um administrador quando o seu mac pedir. depois, tente novamente.

macos.copy.setupcouldntreachyourjournal = não foi possível conectar ao seu diário. tente novamente.

macos.copy.setupcouldntverifymark = não foi possível verificar a marca do seu diário. tente novamente.

macos.copy.setupcreatejournalchoice = criar o seu diário neste mac

macos.copy.setupjournalcardbody = tudo o que o app solstone recebe entra no seu diário. o seu diário fica num computador que você escolhe.

macos.copy.setupjournalstillbeingsetup = o seu diário ainda está em configuração.

macos.copy.setupmicrophonestatusoff = microfone desativado

macos.copy.setupmicrophonestatuson = microfone ativado

macos.copy.setupmicrophonestatuspaused = microfone em pausa

macos.copy.setupopeningyourjournal = abrindo o seu diário…

macos.copy.setupopenthejournalapptocontinue = abra o app do diário e continue.

macos.copy.setupscreenandcomputersound = tela e som do computador

macos.copy.setupscreenexplainer = a sua tela entra no seu diário, com os apps que você usa e os títulos das janelas. ela fica desativada até você ativar.

macos.copy.setupscreenheadline = compartilhe a sua tela

macos.copy.setupscreenleftout = 1Password, Bitwarden e os outros apps gerenciadores de senhas listados nas configurações ficam de fora, mas um gerenciador de senhas dentro do navegador não fica.

macos.copy.setupscreenshowshere = a sua tela aparece aqui quando estiver ativada.

macos.copy.setupscreenstatusoff = tela desativada

macos.copy.setupscreenstatuson = tela ativada

macos.copy.setupscreenstatuspaused = tela em pausa

macos.copy.setupscreenstorage = o que você compartilha fica neste mac até entrar no seu diário, nos seus próprios dispositivos. o seu diário continua sempre privado, e só seu.

macos.copy.setupturnonscreen = ativar a tela

macos.copy.setupwelcomeheadline = boas-vindas ao solstone.

macos.copy.shortcuterrorcmdorctrl = use command ou control com outra tecla.

macos.copy.shortcuterrorconflict = este atalho é usado pelo macos. escolha outro.

macos.copy.shortcuterrorunavailable = este atalho não está disponível. escolha outro.

macos.copy.shortcutmenurecovery = atalho indisponível. abra as configurações para escolher outro.

macos.copy.shortcutpermissionnote = não é necessária nenhuma permissão extra do macos.

macos.copy.shortcutpress = pressione um atalho

macos.copy.shortcutsectiondescription = pausar ou retomar de qualquer app

macos.copy.shortcutsectiontitle = atalho de teclado

macos.copy.shortcutset = definir atalho

macos.copy.sourcesbrowsercannotstart = as páginas do navegador não podem começar agora.

macos.copy.sourcesbrowserdeliveryfailed = guardado neste mac, sem chegar ao seu diário agora

macos.copy.sourcesbrowserdiscardfailed = não foi possível terminar de descartar. o que resta continua neste mac.

macos.copy.sourcesbrowserdraining = as páginas do navegador estão desativadas. nada de novo é recebido dos seus navegadores. desativá-las não segura o que já está guardado neste mac.

macos.copy.sourcesbrowserfull = o espaço neste mac para o que você compartilha dos seus navegadores está cheio.

macos.copy.sourcesbrowserheadlineready = ativado · só páginas do navegador

macos.copy.sourcesbrowserheadlinewaiting = ativado · aguardando um navegador conectar

macos.copy.sourcesbrowserintakeoff = as páginas do navegador estão desativadas. nada de novo é recebido dos seus navegadores.

macos.copy.sourcesbrowserlostandheld = algumas páginas do navegador não puderam ser guardadas, então não vão entrar no seu diário. páginas novas do navegador não estão sendo recebidas agora.

macos.copy.sourcesbrowserneedsappupdate = precisa de uma atualização do app solstone

macos.copy.sourcesbrowserneedsextupdate = precisa de uma atualização da extensão

macos.copy.sourcesbrowsernewerextension = a extensão solstone num navegador precisa de um app solstone mais novo. veja em atualizações.

macos.copy.sourcesbrowserpaused = em pausa com o resto do app solstone, a menos que a extensão solstone esteja definida para continuar. pausar não segura o que já foi recebido.

macos.copy.sourcesbrowserregistrationbroken = os seus navegadores não encontram o app solstone neste mac.

macos.copy.sourcesbrowsersafarioff = desativado no Safari. marque o solstone em extensões para ativar.

macos.copy.sourcesbrowsersafarion = ativado no Safari

macos.copy.sourcesbrowsersafarisettingsaction = abrir os ajustes do Safari

macos.copy.sourcesbrowsersafarisettingsfailed = não foi possível abrir os ajustes do Safari. no Safari, abra os ajustes e depois extensões.

macos.copy.sourcesbrowsersafariunavailable = não é possível verificar a extensão solstone no Safari

macos.copy.sourcesbrowsersnohistory = nenhum navegador conectado ainda

macos.copy.sourcesbrowserstale = algumas páginas do navegador esperam há mais de uma semana para entrar no seu diário. elas continuam guardadas neste mac.

macos.copy.sourcesbrowserunknown = o estado do navegador ainda não é conhecido.

macos.copy.sourcesgrantorchange = permita o acesso abaixo, ou ative a outra fonte no lugar.

macos.copy.sourceshelp = o que você ativa aqui entra no seu diário.

macos.copy.sourcesnone = todas as fontes estão desativadas

macos.copy.sourcesnone2 = as duas fontes estão desativadas

macos.copy.sourcesnonegranted = o que você ativou ainda não foi permitido

macos.copy.sourcesnonereason = nada de novo é recebido até você ativar uma de novo. desativar as fontes não segura o que já está guardado neste mac.

macos.copy.sourcesnonereason2 = nada está entrando no seu diário até você ativar uma de novo.

macos.copy.sourcesopenaction = abrir fontes →

macos.copy.sourcesrestart = reiniciar agora

macos.copy.sourcesrestartready = permitido. o solstone precisa reiniciar antes que o que está na sua tela possa entrar no seu diário.

macos.copy.sourcesscreendenied = acesso à tela não permitido. o microfone pode funcionar sozinho.

macos.copy.sourcessegmentsexplainer = as telas e o áudio que você ativa aqui entram no seu diário em segmentos de cinco minutos. até o seu diário confirmar o recebimento, eles aguardam neste mac. por padrão, a cópia local confirmada é removida.

macos.copy.sourcesunavailable = a fonte que você ativou não iniciou

macos.copy.sourcesunavailablereason = o dispositivo pode estar em uso por outro app, ou desconectado.

macos.copy.stepof = passo { $n } de { $m }

macos.copy.theappisntavailable = o app não está disponível

macos.copy.theappsconnectioncouldntbe = não foi possível verificar a conexão do app

macos.copy.theappsfilescouldntbe = não foi possível verificar os arquivos do app

macos.copy.thebrowsersetupcouldntbechanged = não foi possível alterar a configuração do navegador

macos.copy.thesetupcouldntbechecked = não foi possível verificar a configuração

macos.copy.thismacissetupfora = este mac está configurado para um diário em { $address }, então vincular de novo exige um link de pareamento desse diário. pegue um na página de rede dele e cole abaixo.

macos.copy.tried = tentado: { $last }

macos.copy.triedand = tentados: { $value } e { $last }

macos.desktopshellmodel.activitycouldntbesavedcheckfreespaceonthismac = não foi possível salvar a atividade. confira o espaço livre neste mac.

macos.desktopshellmodel.activityisstillon = a atividade na tela continua ativada.

macos.desktopshellmodel.addthesolstoneextensiontoabrowseronthismac = adicione a extensão solstone a um navegador neste mac.

macos.desktopshellmodel.ascreencouldntstart = uma tela não conseguiu iniciar.

macos.desktopshellmodel.ascreenisntcomingthrough = uma tela não está chegando.

macos.desktopshellmodel.audio = áudio

macos.desktopshellmodel.browserpagesstartonceyoupairthismacwithajourn = as páginas do navegador começam quando você parear este mac com um diário.

macos.desktopshellmodel.checkforupdates = buscar atualizações…

macos.desktopshellmodel.chooseavaulttostart = escolha um cofre para começar.

macos.desktopshellmodel.connected = conectado

macos.desktopshellmodel.goodafternoon = boa tarde

macos.desktopshellmodel.goodevening = boa noite

macos.desktopshellmodel.goodmorning = bom dia

macos.desktopshellmodel.hoursago.plural = { $count ->
    [one] há { $count } hora
    [many] há { $count } de horas
   *[other] há { $count } horas
}

macos.desktopshellmodel.items.plural = { $count ->
    [one] { $display } item
    [many] { $display } de itens
   *[other] { $display } itens
}

macos.desktopshellmodel.lessthanaminute = menos de um minuto

macos.desktopshellmodel.microphoneaccessisoffforthesolstoneapp = o acesso ao microfone está desativado para o app solstone.

macos.desktopshellmodel.minutes.plural = { $count ->
    [one] { $display } minuto
    [many] { $display } de minutos
   *[other] { $display } minutos
}

macos.desktopshellmodel.needsattention = { $value0 }{ $slot0 }precisa de atenção

macos.desktopshellmodel.notes.plural = { $count ->
    [one] { $display } nota
    [many] { $display } de notas
   *[other] { $display } notas
}

macos.desktopshellmodel.nothingyet = nada ainda

macos.desktopshellmodel.notreachingyourjournalrightnow = sem conectar ao seu diário agora

macos.desktopshellmodel.onthesitesyouallowthesolstoneextensiontakesin = nos sites que você permite, a extensão solstone recebe o texto da página e o layout aproximado, e tudo entra no seu diário.

macos.desktopshellmodel.opensettings = abrir configurações

macos.desktopshellmodel.pages.plural = { $count ->
    [one] { $display } página
    [many] { $display } de páginas
   *[other] { $display } páginas
}

macos.desktopshellmodel.pairagain = parear de novo

macos.desktopshellmodel.pausedlessthanaminuteleft = em pausa, falta menos de um minuto

macos.desktopshellmodel.pauseduntilyouresume = em pausa até você retomar

macos.desktopshellmodel.photos.plural = { $count ->
    [one] { $display } foto
    [many] { $display } de fotos
   *[other] { $display } fotos
}

macos.desktopshellmodel.readytosetup = pronto para configurar

macos.desktopshellmodel.screenrecordingisoffforthesolstoneapp = a gravação da tela está desativada para o app solstone.

macos.desktopshellmodel.settingup = configurando

macos.desktopshellmodel.since = { $value0 }, desde{ $slot0 }{ $value1 }

macos.desktopshellmodel.syncblocked = o seu diário não recebe itens novos agora

macos.desktopshellmodel.syncinglinger = sincronizando

macos.desktopshellmodel.thesolstoneappneedsmicrophoneaccess = o app solstone precisa de acesso ao microfone.

macos.desktopshellmodel.thesolstoneappneedsscreenrecordingaccess = o app solstone precisa de acesso à gravação da tela.

macos.desktopshellmodel.thesolstoneapptakesinyourtmuxsessionsandallof = o app solstone recebe as suas sessões do tmux, e tudo isso entra no seu diário. precisa do tmux neste mac e funciona em qualquer sessão de terminal, inclusive quando você acessa este mac por SSH.

macos.desktopshellmodel.tmuxisntinstalled = o tmux não está instalado.

macos.desktopshellmodel.turnitonanytime = você pode ativar quando quiser.

macos.desktopshellmodel.updateready = atualização pronta · instala quando você encerrar e reabrir

macos.desktopshellmodel.whilethisisonthesolstoneapptakesinsoundfromyo = enquanto isto está ativado, o app solstone recebe o som dos seus microfones e o som que o seu mac reproduz, e tudo isso entra no seu diário.

macos.desktopshellmodel.whilethisisonthesolstoneapptakesinwhatsonyour = enquanto isto está ativado, o app solstone recebe o que está na sua tela e os apps e janelas que você está usando, e tudo isso entra no seu diário.

macos.desktopshellmodel.withcomputersound = com som do computador

macos.desktopshellmodel.withcomputersoundandactivity = com som do computador e atividade

macos.desktopshellmodel.yesterday = ontem

macos.desktopshellviews.addmore = adicionar mais

macos.desktopshellviews.addmoresources = adicionar mais, fontes

macos.desktopshellviews.alreadyonhome = já está no início

macos.desktopshellviews.close = fechar

macos.desktopshellviews.home = ‹ início

macos.desktopshellviews.home2 = início

macos.desktopstatuspane.allcaughtup = tudo em dia

macos.desktopstatuspane.cantcheckwaiting = não foi possível verificar o que aguarda neste dispositivo agora

macos.desktopstatuspane.confirmthemark = confirmar a marca

macos.desktopstatuspane.connectajournal = conectar um diário

macos.desktopstatuspane.connecting = conectando…

macos.desktopstatuspane.connection = conexão

macos.desktopstatuspane.everythingisinyour = tudo está no seu diário

macos.desktopstatuspane.nothingwaitingtosync = nada aguardando sincronizar

macos.desktopstatuspane.onthisdevice = neste dispositivo

macos.desktopstatuspane.remove = excluir{ $slot0 }{ $value0 }?

macos.desktopstatuspane.status = estado

macos.desktopstatuspane.thisremovesthecopyonthisdevicesowhatyourjourn = isto exclui a cópia neste dispositivo, então o que o seu diário não recebeu não vai chegar lá.

macos.desktopstatuspane.unwrittenremovefailed = não foi possível excluir esta cópia deste dispositivo. tente novamente.

macos.desktopstatuspane.waitingonthisdevice = aguardando neste dispositivo

macos.desktopstatuspane.waitingtosync = aguardando sincronizar

macos.desktopstatuspane.whatiswaiting = o que aguarda

macos.desktopstatuspane.yourjournalcouldnttakeallofthis = o seu diário não conseguiu receber tudo isto.

macos.diagnostics.backlog = pending={ $count } · oldest_pending_folder_age_s={ $age } · preserved_failure_folders={ $preserved } (entrega desconhecida)

macos.diagnostics.unavailable = indisponível

macos.folders.accessoff = o acesso a { $folder } está desativado para o app solstone.

macos.folders.addfolder = adicionar uma pasta

macos.folders.alreadyadded = { $folder } já foi adicionada.

macos.folders.backfillstatus = os dias mais antigos são processados depois dos recentes. acompanhe o progresso no estado, no seu diário.

macos.folders.bringin = { $count ->
    [one] importar { $count } item
    [many] importar { $count } de itens
   *[other] importar { $count } itens
}

macos.folders.bringinolder = importar arquivos mais antigos

macos.folders.cantread = { $count ->
    [one] não foi possível ler { $count } arquivo.
    [many] não foi possível ler { $count } de arquivos.
   *[other] não foi possível ler { $count } arquivos.
}

macos.folders.checkingfolder = verificando esta pasta…

macos.folders.chooseatleastone = escolha pelo menos um tipo para importar.

macos.folders.choosefolder = escolher uma pasta

macos.folders.cloud.confirmbody.icloud = ativar isto baixa só os arquivos cujo conteúdo pode entrar. o que corresponde entra no seu diário, e cada cópia baixada é removida deste mac depois. os seus arquivos continuam no iCloud, sem alteração. os downloads aguardam durante o Modo Pouca Energia, no repouso ou numa conexão limitada ou com modo de poucos dados.

macos.folders.cloud.confirmbody.storage = ativar isto baixa só os arquivos cujo conteúdo pode entrar. o que corresponde entra no seu diário, e a cópia baixada fica neste mac até o seu app de armazenamento liberá-la. os seus arquivos continuam no armazenamento na nuvem, sem alteração. os downloads aguardam durante o Modo Pouca Energia, no repouso ou numa conexão limitada ou com modo de poucos dados.

macos.folders.cloud.confirmsize = cerca de { $size } para baixar.

macos.folders.cloud.confirmtitle.icloud = baixar do iCloud?

macos.folders.cloud.confirmtitle.storage = baixar do armazenamento na nuvem?

macos.folders.cloud.downloading.icloud = { $count ->
    [one] { $count } arquivo para baixar do iCloud.
    [many] { $count } de arquivos para baixar do iCloud.
   *[other] { $count } arquivos para baixar do iCloud.
}

macos.folders.cloud.downloading.storage = { $count ->
    [one] { $count } arquivo para baixar do armazenamento na nuvem.
    [many] { $count } de arquivos para baixar do armazenamento na nuvem.
   *[other] { $count } arquivos para baixar do armazenamento na nuvem.
}

macos.folders.cloud.heading.icloud = iCloud

macos.folders.cloud.heading.storage = armazenamento na nuvem

macos.folders.cloud.hold.lowpower = { $count ->
    [one] { $count } arquivo aguarda download. em pausa enquanto o Modo Pouca Energia está ativado.
    [many] { $count } de arquivos aguardam download. em pausa enquanto o Modo Pouca Energia está ativado.
   *[other] { $count } arquivos aguardam download. em pausa enquanto o Modo Pouca Energia está ativado.
}

macos.folders.cloud.hold.metered = { $count ->
    [one] { $count } arquivo aguarda download. em pausa numa conexão limitada ou com modo de poucos dados.
    [many] { $count } de arquivos aguardam download. em pausa numa conexão limitada ou com modo de poucos dados.
   *[other] { $count } arquivos aguardam download. em pausa numa conexão limitada ou com modo de poucos dados.
}

macos.folders.cloud.hold.offline = { $count ->
    [one] { $count } arquivo aguarda download. em pausa enquanto este mac está offline.
    [many] { $count } de arquivos aguardam download. em pausa enquanto este mac está offline.
   *[other] { $count } arquivos aguardam download. em pausa enquanto este mac está offline.
}

macos.folders.cloud.hold.sleeping = { $count ->
    [one] { $count } arquivo aguarda download. em pausa enquanto este mac está em repouso.
    [many] { $count } de arquivos aguardam download. em pausa enquanto este mac está em repouso.
   *[other] { $count } arquivos aguardam download. em pausa enquanto este mac está em repouso.
}

macos.folders.cloud.offnote.icloud = o conteúdo de arquivos guardados só no iCloud não entra até você ativar isto ou abri-los neste mac.

macos.folders.cloud.offnote.storage = o conteúdo de arquivos guardados só no armazenamento na nuvem não entra até você ativar isto ou abri-los neste mac.

macos.folders.cloud.onnote.icloud = só são baixados os arquivos cujo conteúdo pode entrar. o que corresponde entra no seu diário, e cada cópia baixada é removida deste mac depois.

macos.folders.cloud.onnote.storage = só são baixados os arquivos cujo conteúdo pode entrar. o que corresponde entra no seu diário, e a cópia baixada fica neste mac até o seu app de armazenamento liberá-la.

macos.folders.cloud.previewoff.icloud = { $count ->
    [one] mais { $count } está só no iCloud ({ $size })
    [many] mais { $count } de arquivos estão só no iCloud ({ $size })
   *[other] mais { $count } estão só no iCloud ({ $size })
}

macos.folders.cloud.previewoff.storage = { $count ->
    [one] mais { $count } está só no armazenamento na nuvem ({ $size })
    [many] mais { $count } de arquivos estão só no armazenamento na nuvem ({ $size })
   *[other] mais { $count } estão só no armazenamento na nuvem ({ $size })
}

macos.folders.cloud.previewon.icloud = { $count ->
    [one] { $count } destes baixa primeiro do iCloud ({ $size })
    [many] { $count } destes baixam primeiro do iCloud ({ $size })
   *[other] { $count } destes baixam primeiro do iCloud ({ $size })
}

macos.folders.cloud.previewon.storage = { $count ->
    [one] { $count } destes baixa primeiro do armazenamento na nuvem ({ $size })
    [many] { $count } destes baixam primeiro do armazenamento na nuvem ({ $size })
   *[other] { $count } destes baixam primeiro do armazenamento na nuvem ({ $size })
}

macos.folders.cloud.toggle.icloud = baixar do iCloud

macos.folders.cloud.toggle.storage = baixar do armazenamento na nuvem

macos.folders.cloud.waitingoff.icloud = { $count ->
    [one] { $count } arquivo está só no iCloud, então ainda não pode entrar.
    [many] { $count } de arquivos estão só no iCloud, então ainda não podem entrar.
   *[other] { $count } arquivos estão só no iCloud, então ainda não podem entrar.
}

macos.folders.cloud.waitingoff.storage = { $count ->
    [one] { $count } arquivo está só no armazenamento na nuvem, então ainda não pode entrar.
    [many] { $count } de arquivos estão só no armazenamento na nuvem, então ainda não podem entrar.
   *[other] { $count } arquivos estão só no armazenamento na nuvem, então ainda não podem entrar.
}

macos.folders.estdays = { $count ->
    [one] { $count } dia
    [many] { $count } de dias
   *[other] { $count } dias
}

macos.folders.estgloss = arquivos alterados em até 5 minutos compartilham um segmento. arquivos só de detalhes não consomem pensamentos.

macos.folders.estheading = trabalho estimado no seu diário

macos.folders.estoffline = a estimativa do diário fica indisponível enquanto o seu diário está offline. você ainda pode confirmar, e os arquivos aguardam neste mac.

macos.folders.estsegments = { $count ->
    [one] ~{ $count } segmento
    [many] ~{ $count } de segmentos
   *[other] ~{ $count } segmentos
}

macos.folders.estthoughts = { $count ->
    [one] ~{ $count } pensamento
    [many] ~{ $count } de pensamentos
   *[other] ~{ $count } pensamentos
}

macos.folders.estunpaired = conecte um diário para ver uma estimativa. você ainda pode confirmar, e os arquivos aguardam neste mac.

macos.folders.estvalues = { $segments } · { $days } · { $thoughts }

macos.folders.facetheading = faceta (opcional)

macos.folders.facethelpactive = segmentos novos desta pasta entram em { $facet }.

macos.folders.facethelpnone = escolha uma faceta para adicioná-la aos segmentos desta pasta.

macos.folders.facethelpsetup = todo segmento desta pasta entra em { $facet }.

macos.folders.facetjournalupdate = atualize o seu diário para escolher uma faceta.

macos.folders.facetnone = nenhuma

macos.folders.facetoffline = facetas indisponíveis enquanto o seu diário está offline.

macos.folders.facetunpaired = conecte um diário para escolher uma faceta.

macos.folders.fallback = { $count ->
    [one] não foi possível adicionar o conteúdo de { $count } arquivo, então só os detalhes dele entraram.
    [many] não foi possível adicionar o conteúdo de { $count } de arquivos, então só os detalhes deles entraram.
   *[other] não foi possível adicionar o conteúdo de { $count } arquivos, então só os detalhes deles entraram.
}

macos.folders.finishsetup = termine de configurar { $folder }.

macos.folders.icloudnote = arquivos guardados só no iCloud ou em outro app de armazenamento na nuvem continuam lá, a menos que você ative os downloads na nuvem para essa pasta ou os abra neste mac.

macos.folders.intro = enquanto isto está ativado, o app solstone recebe as alterações das pastas que você escolhe e as adiciona ao seu diário em segmentos de cinco minutos.

macos.folders.journalupdate = aguardando uma atualização do diário. as alterações aguardam neste mac.

macos.folders.kind.documents = documentos

macos.folders.kind.documents.desc = PDFs e documentos de texto mais longos. as revisões entram depois de uma hora sem salvamentos.

macos.folders.kind.notes = notas

macos.folders.kind.notes.desc = notas em Markdown e em texto. as alterações entram enquanto você as edita.

macos.folders.kind.other = outros arquivos (só nomes e detalhes)

macos.folders.kind.other.desc = instaladores, áudio, vídeo e outros arquivos. só entram nomes, tamanhos e detalhes do arquivo, nunca o conteúdo.

macos.folders.kind.photos = fotos

macos.folders.kind.photos.desc = fotos e outras imagens.

macos.folders.kind.screenshots = capturas de tela

macos.folders.kind.screenshots.desc = capturas de tela salvas nesta pasta.

macos.folders.kind.transcripts = transcrições

macos.folders.kind.transcripts.desc = legendas e transcrições salvas.

macos.folders.kindsgoingforward = as alterações nestes tipos valem daqui para a frente. o que já está no seu diário continua lá.

macos.folders.label = pastas

macos.folders.many = { $count ->
    [one] { $count } pasta
    [many] { $count } de pastas
   *[other] { $count } pastas
}

macos.folders.missing = { $folder } não está mais neste mac.

macos.folders.needattentionmany = { $count ->
    [one] { $count } pasta precisa de atenção
    [many] { $count } de pastas precisam de atenção
   *[other] { $count } pastas precisam de atenção
}

macos.folders.norepeat = itens que já estão no seu diário não são importados de novo.

macos.folders.nothinguntilconfirm = nada desta pasta entra até você confirmar.

macos.folders.off = esta pasta está desativada. o que já está no seu diário continua lá.

macos.folders.oneintro = enquanto isto está ativado, o app solstone recebe as alterações de { $folder } e as adiciona ao seu diário em segmentos de cinco minutos.

macos.folders.openfolder = abrir { $folder }

macos.folders.otheroff = só os tipos que você escolhe entram no seu diário. se um desses arquivos for grande demais ou não puder ser lido, só o nome e os detalhes entram.

macos.folders.otheron = para arquivos fora dos tipos que você escolhe, inclusive tipos de arquivo não reconhecidos, só os nomes e os detalhes entram no seu diário. arquivos dos tipos que você escolhe que são grandes demais ou não podem ser lidos também entram como nomes e detalhes.

macos.folders.overlapbody = arquivos nos dois lugares podem entrar no seu diário duas vezes. você pode escolher outra pasta ou usar esta mesmo assim.

macos.folders.overlapchoose = escolher outra pasta

macos.folders.overlapoverride = usar esta pasta mesmo assim

macos.folders.pausedfolder = você pausou a sincronização desta pasta. as alterações aguardam neste mac até você retomar.

macos.folders.pausedmac = as alterações aguardam neste mac.

macos.folders.photos.chooseinjournal = escolher o que entra

macos.folders.photos.chooseolderinjournal = escolher fotos mais antigas no seu diário

macos.folders.photos.exportgeneric = isto parece uma exportação de fotos. abra o seu diário para ver os detalhes.

macos.folders.photos.exporttakeout = isto parece uma exportação do Google Takeout. abra o seu diário para ver os detalhes.

macos.folders.photos.futureonlynote = vale para fotos novas adicionadas daqui para a frente. as fotos mais antigas continuam como estão, a menos que você as analise para escolher no seu diário.

macos.folders.photos.heading = fotos nesta pasta

macos.folders.photos.interpretation = que tipo de pasta é esta

macos.folders.photos.interpretationnote = coleções pessoais de fotos deixam o seu diário escolher entre as fotos com data nesta pasta. pastas mistas deixam as fotos de fora, a menos que tenham data e uma avaliação positiva, uma legenda ou palavras-chave, ou que você as inclua no seu diário.

macos.folders.photos.keeporiginals = manter os arquivos originais das fotos

macos.folders.photos.keeporiginalsnote = cópias pequenas das fotos escolhidas entram por padrão. ativar isto mantém os arquivos originais (até 64 MB, em formatos aceitos) daqui para a frente, para fotos escolhidas a partir de agora. as fotos que já estão no seu diário continuam como estão.

macos.folders.photos.mixed = pasta mista

macos.folders.photos.openjournal = abrir no seu diário

macos.folders.photos.personal = coleção pessoal de fotos

macos.folders.photos.scanolder = analisar fotos mais antigas

macos.folders.photos.setupintro = o app solstone analisa os detalhes das fotos primeiro para o seu diário poder contar o que há aqui. nenhuma foto entra até você escolher até onde voltar, no seu diário.

macos.folders.photos.statuschoose = análise concluída. abra o seu diário para ver as contagens e escolher o que entra.

macos.folders.photos.statuscounts = { $selected ->
    [one] { $inJournal } de { $selectedDisplay } foto escolhida no seu diário
    [many] { $inJournal } de { $selectedDisplay } de fotos escolhidas no seu diário
   *[other] { $inJournal } de { $selectedDisplay } fotos escolhidas no seu diário
}

macos.folders.photos.statusinjournal = { $count ->
    [one] { $display } foto no seu diário
    [many] { $display } de fotos no seu diário
   *[other] { $display } fotos no seu diário
}

macos.folders.photos.statusnone = nenhuma foto escolhida ainda.

macos.folders.photos.statusolderscanned = fotos mais antigas analisadas. abra o seu diário para ver as contagens e escolher até onde voltar.

macos.folders.photos.statusoriginals = { $count ->
    [one] { $display } arquivo original escolhido
    [many] { $display } de arquivos originais escolhidos
   *[other] { $display } arquivos originais escolhidos
}

macos.folders.photos.statuspaused = a seleção de fotos está em pausa. nenhuma foto está entrando.

macos.folders.photos.statusscanning = analisando os detalhes das fotos… nenhuma foto está entrando durante a análise.

macos.folders.photos.statusscanpaused = análise de fotos em pausa. mantenha o app solstone aberto para terminar de analisar os detalhes.

macos.folders.photos.statusunavailable = { $count ->
    [one] { $display } foto indisponível
    [many] { $display } de fotos indisponíveis
   *[other] { $display } fotos indisponíveis
}

macos.folders.photos.statusundated = { $count ->
    [one] { $display } foto sem a data em que foi tirada. revise no seu diário.
    [many] { $display } de fotos sem a data em que foram tiradas. revise no seu diário.
   *[other] { $display } fotos sem a data em que foram tiradas. revise no seu diário.
}

macos.folders.photos.statuswaiting = { $count ->
    [one] { $display } foto aguardando neste mac
    [many] { $display } de fotos aguardando neste mac
   *[other] { $display } fotos aguardando neste mac
}

macos.folders.photos.statuswaitingnew = aguardando fotos novas.

macos.folders.photos.useselection = escolher fotos com o seu diário

macos.folders.photos.useselectionoff = as fotos que já existem continuam como estão. ativar isto vale só para fotos novas adicionadas daqui para a frente.

macos.folders.photos.useselectionon = o app solstone lê os detalhes das fotos para o seu diário escolher quais fotos importar antes de o app ler os arquivos completos.

macos.folders.preview = prévia

macos.folders.previewboth = { $content } · { $meta }

macos.folders.previewcontentonly = { $count ->
    [one] { $count } arquivo com conteúdo ({ $size })
    [many] { $count } de arquivos com conteúdo ({ $size })
   *[other] { $count } arquivos com conteúdo ({ $size })
}

macos.folders.previewcount = { $count ->
    [one] { $count } item
    [many] { $count } de itens
   *[other] { $count } itens
}

macos.folders.previewfailed = não foi possível ler esta pasta para contar o que há dentro.

macos.folders.previewmetaonly = { $count ->
    [one] { $count } outro arquivo (só detalhes)
    [many] { $count } de outros arquivos (só detalhes)
   *[other] { $count } outros arquivos (só detalhes)
}

macos.folders.previewspan = { $count ->
    [one] { $count } item · { $start } a { $end }
    [many] { $count } de itens · { $start } a { $end }
   *[other] { $count } itens · { $start } a { $end }
}

macos.folders.previewzero = 0 itens existentes selecionados

macos.folders.refused = o app solstone não consegue abrir esta pasta. escolha outra pasta.

macos.folders.refusedstorage = esse app de armazenamento não deixa o app solstone abrir esta pasta. escolha uma pasta neste mac.

macos.folders.remove = remover pasta

macos.folders.removebody = nada mais desta pasta vai entrar no seu diário. o que já está no seu diário continua lá, e nada em { $folder } muda.

macos.folders.removeheading = remover { $folder } do app solstone?

macos.folders.repointfailed = não foi possível mudar para essa pasta. tente novamente.

macos.folders.scopenote = inclui subpastas. downloads incompletos aguardam até terminar. arquivos ocultos são ignorados.

macos.folders.stays = o que já está no seu diário continua lá se você excluir um arquivo da pasta, pausar ou desativar isto.

macos.folders.two = { $first }, { $second }

macos.folders.unpaired = as alterações aguardam neste mac até você conectar um diário.

macos.folders.unreadable = não é possível ler { $folder }.

macos.folders.whatcomesin = o que entra

macos.journalimporthost.allfiles = todos os arquivos

macos.journalimporthost.filetypefilter = tipos de arquivo

macos.journalmarkgeneric.mark = marca

macos.journalmarkgeneric.notpresented = não · apresentada

macos.journalmarkgeneric.unavailable = indisponível

macos.journalmarkgeneric.yourjournal = seu · diário

macos.journalmarkgeneric.yourjournalmarknotreadyet = seu diário, marca ainda não lida

macos.journalmarkgeneric.yourjournalnotsetupyet = o seu diário, ainda não configurado

macos.journalmarkgeneric.yourjournalsmarkunavailablerightnow = a marca do seu diário, indisponível agora

macos.journalwindow.exitfullscreen = sair da tela cheia

macos.list.andpair = { $first } e { $last }

macos.list.orpair = { $first } ou { $last }

macos.local.accept = quando você confirmar, as lembranças que aguardam vão para este diário.

macos.local.added = adicionado { $time }

macos.local.connect = conectar o seu diário

macos.local.count = { $count ->
    [one] { $count } lembrança aguardando
    [many] { $count } de lembranças aguardando
   *[other] { $count } lembranças aguardando
}

macos.local.create = criar o seu diário

macos.local.demodevices = dispositivos

macos.local.demonetwork = rede

macos.local.demopair = parear um dispositivo

macos.local.demowhere = mostrar onde

macos.local.doorcreate = configurar um diário

macos.local.doorhaveone = eu já tenho um

macos.local.doorhaveonesub = cole um link de pareamento do seu diário

macos.local.existing = eu já tenho um diário

macos.local.find = abra o painel do seu diário no computador em que ele está em execução, ou em qualquer dispositivo já pareado com ele.

macos.local.injournal = no seu diário

macos.local.more = num celular, comece por "mais".

macos.local.range = conecte o seu diário primeiro, para escolher até onde voltar só uma vez.

macos.local.replay = repetir a animação

macos.local.save = este dispositivo não conseguiu salvar a sua escolha. tente novamente.

macos.local.start = vamos começar a lembrar

macos.local.steps = na página de rede, role até dispositivos e escolha parear um dispositivo.

macos.local.tile = conecte o seu diário para abrir este tile.

macos.local.unknown = este mac não conseguiu contar tudo o que aguarda.

macos.local.waiting = as suas lembranças aguardam neste dispositivo até você conectar o seu diário.

macos.local.welcome = você pode começar agora. as suas lembranças aguardam neste dispositivo até você conectar o seu diário.

macos.localaccess.noreason = nenhum motivo informado

macos.menu.quitsolstone = encerrar solstone

macos.menu.yourjournalneedsanewlink = o seu diário precisa de um link novo →

macos.pairing.alreadypaired = este mac já está pareado. o pareamento atual não mudou.

macos.pairing.compare = compare as duas imagens, as cores e os ângulos, e as duas palavras com a marca na página de rede do seu diário.

macos.pairing.details = marca completa

macos.pairing.disconnectfirst = este mac já está pareado. desconecte este mac primeiro para parear um diário novo. o pareamento atual não mudou.

macos.pairingcoordinator.couldntreachyourjournalatmakesureitsrunningth = não foi possível conectar ao seu diário em{ $slot0 }{ $value0 }. confira se ele está em execução e tente novamente.

macos.pairingcoordinator.couldntreachyourjournalmakesureitsrunningthen = não foi possível conectar ao seu diário. confira se ele está em execução e tente novamente.

macos.pairingcoordinator.localnetworkaccessisoff = o acesso à rede local está desativado para o app solstone, então não foi possível conectar ao seu diário. ative o solstone em Ajustes do Sistema › Privacidade e Segurança › Rede Local e tente novamente.

macos.pairingcoordinator.losttheconnectiontoyourjournalbeforeitanswere = a conexão com o seu diário caiu antes da resposta. tente novamente.

macos.pairingcoordinator.pairingcouldntreachyourjournalcheckyourconnec = o pareamento não conseguiu conectar ao seu diário. confira a sua conexão e tente novamente.

macos.pairingcoordinator.pairingcouldntstartonthismactryagain = o pareamento não conseguiu começar neste mac. tente novamente.

macos.pairingcoordinator.pairinglinkaddresstypeisunsupported = tipo de endereço do link de pareamento sem suporte:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkcontainsaninvalidcharacter = o link de pareamento contém um caractere inválido:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkcontainsinvalidencodeddata = o link de pareamento contém dados codificados inválidos

macos.pairingcoordinator.pairinglinkfingerprinttypeisunsupported = tipo de impressão digital do link de pareamento sem suporte:{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkismissingitscode = falta o código do link de pareamento

macos.pairingcoordinator.pairinglinkmustusegosolstoneapp = o link de pareamento precisa usar go.solstone.app

macos.pairingcoordinator.pairinglinkmustusegosolstoneappgot = o link de pareamento precisa usar go.solstone.app, mas usa{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkmustusehttps = o link de pareamento precisa usar https

macos.pairingcoordinator.pairinglinkmustusehttpsgot = o link de pareamento precisa usar https, mas usa{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkpathmustbepgot = o caminho do link de pareamento precisa ser /p, mas é{ $slot0 }{ $value0 }

macos.pairingcoordinator.pairinglinkrelayoriginisinvalid = a origem do retransmissor no link de pareamento é inválida

macos.pairingcoordinator.pairinglinkversionisunsupported = versão do link de pareamento sem suporte:{ $slot0 }{ $value0 }

macos.pairingcoordinator.thislinkisforadifferentjournalgetafreshlinkfr = este link é de outro diário. pegue um link novo no diário que você quer.

macos.pairingcoordinator.thispairingwindowclosedorexpiredgetafreshlink = o tempo para parear acabou. pegue um link novo na página de rede do seu diário e tente novamente.

macos.pairingcoordinator.yourjournaldidntacceptthispairinglinkgetafres = o seu diário não aceitou este link de pareamento. pegue um link novo na página de rede dele e tente novamente.

macos.photos.action.checknow = verificar agora

macos.photos.action.choose = escolher o que entra

macos.photos.action.openjournal = abrir as fotos no seu diário

macos.photos.action.scan = analisar a sua biblioteca

macos.photos.action.turnoff = desativar as fotos

macos.photos.action.turnon = ativar as fotos

macos.photos.fact.keepswhatsin = o que já está no seu diário continua lá quando você pausa ou desativa isto.

macos.photos.fact.staysifdeleted = uma foto que já está no seu diário continua lá se você a apagar do Fotos.

macos.photos.hint.scan = analisa os detalhes da sua biblioteca de fotos para você abrir o seu diário e escolher o que entra.

macos.photos.hint.turnon = pede ao macos acesso às suas fotos.

macos.photos.label = fotos

macos.photos.page.alreadygranted = o acesso às fotos já está ativado para o app solstone.

macos.photos.page.checkretrying = o app solstone não conseguiu verificar se há fotos novas. ele tenta de novo na próxima verificação.

macos.photos.page.off = as fotos estão desativadas. o que já está no seu diário continua lá.

macos.photos.page.scandone = análise concluída. nenhuma foto entra até você escolher até onde voltar no seu diário.

macos.photos.page.scanning.starting = analisando a sua biblioteca… só detalhes, nenhuma foto importada ainda.

macos.photos.page.steady.all = em dia. veja as contagens do que ficou de fora, pause ou desative no seu diário.

macos.photos.page.steady.widen = em dia. amplie o intervalo, veja as contagens do que ficou de fora, pause ou desative no seu diário.

macos.photos.page.systemlibrary = se você mantém mais de uma biblioteca de fotos, só a Biblioteca de Fotos do Sistema entra.

macos.photos.page.whatittakesin = enquanto isto está ativado, o app solstone lê os detalhes das fotos da sua biblioteca para o seu diário escolher quais fotos pertencem aos seus dias. depois ele recebe cópias pequenas só dessas e as adiciona ao seu diário. os originais continuam na sua biblioteca, fotos ocultas nunca são lidas, e nada na sua biblioteca muda.

macos.photos.reason.albumcheck = seu diário não conseguiu confirmar quais fotos você tirou, então a sincronização de fotos parou em vez de correr o risco de deixar fotos suas de fora. verifique se há uma atualização do solstone.

macos.photos.reason.checkfailed = o app solstone não conseguiu verificar se há fotos novas. ele tenta de novo na próxima verificação. o que já está no seu diário continua lá.

macos.photos.reason.declined = o app solstone não consegue ler as suas fotos. ative o solstone nos Ajustes do Sistema para ativar isto.

macos.photos.reason.drive = a sua biblioteca de fotos está num disco que não está conectado. as fotos voltam a entrar deste mac quando ele retornar.

macos.photos.reason.journaltooold = aguardando uma atualização do diário.

macos.photos.reason.offlater = o acesso às fotos está desativado nos Ajustes do Sistema, então nada de novo entra deste mac. o que já está no seu diário continua lá.

macos.photos.reason.restricted = as fotos estão desativadas para o app solstone por uma restrição neste mac.

macos.photos.reason.scanfailed = o app solstone não conseguiu terminar de analisar a sua biblioteca. ele tenta de novo na próxima verificação.

macos.photos.reason.unavailable = o app solstone não consegue abrir a sua biblioteca de fotos, então nada de novo entra deste mac. ele retoma quando a Biblioteca de Fotos do Sistema abrir no Fotos.

macos.photos.reason.unpaired = conecte o seu diário primeiro para analisar a sua biblioteca e escolher quais fotos entram.

macos.photos.tile.accessoff = o acesso às fotos está desativado.

macos.photos.tile.albumcheck = a sincronização de fotos parou. verifique se há uma atualização do solstone.

macos.photos.tile.checkfailed = não foi possível verificar se há fotos novas. abra para tentar novamente.

macos.photos.tile.checkretrying = não foi possível verificar se há fotos novas. vai tentar de novo.

macos.photos.tile.choose = analisado. abra o seu diário para escolher o que entra.

macos.photos.tile.drive = aguardando o disco com a sua biblioteca de fotos.

macos.photos.tile.paused = em pausa. nenhuma foto está entrando.

macos.photos.tile.restricted = o acesso às fotos está restrito.

macos.photos.tile.scanfailed = não foi possível terminar de analisar a sua biblioteca.

macos.photos.tile.scanning = analisando a sua biblioteca…

macos.photos.tile.steady = do Fotos

macos.photos.tile.unavailable = não é possível abrir a sua biblioteca de fotos.

macos.photos.turnoff.body = isto interrompe as fotos para o seu diário e remove os detalhes analisados da biblioteca. as fotos que já estão no seu diário ficam, e nada muda na sua biblioteca de fotos.

macos.photos.turnoff.title = desativar as fotos?

macos.screenshots.bringin = { $count ->
    [one] importar { $count } captura de tela
    [many] importar { $count } de capturas de tela
   *[other] importar { $count } capturas de tela
}

macos.screenshots.cannotbring = { $count ->
    [one] { $count } captura de tela não pode entrar, então continua na pasta.
    [many] { $count } de capturas de tela não podem entrar, então continuam na pasta.
   *[other] { $count } capturas de tela não podem entrar, então continuam na pasta.
}

macos.screenshots.cannotread = { $count ->
    [one] não foi possível ler { $count } captura de tela.
    [many] não foi possível ler { $count } de capturas de tela.
   *[other] não foi possível ler { $count } capturas de tela.
}

macos.settings.activity = atividade na tela

macos.settings.activityfollowsyourexclusionsitcontinueswhile = a atividade na tela segue o que você deixa de fora. ela continua enquanto a tela e o áudio dão lugar a um vídeo protegido. um título não significa que você assistiu ou leu.

macos.settings.address = endereço

macos.settings.addressesincludethesiteandpathwithout = os endereços incluem o site e o caminho, sem strings de consulta nem fragmentos.

macos.settings.advanced = avançado

macos.settings.agentinstructions = instruções do agente

macos.settings.alertsareoffhistorystayshere = os alertas estão desativados. o histórico fica aqui.

macos.settings.alertsfornewnotes = alertas de notas novas

macos.settings.alreadyallowedreopensolstone = já permitido? reabra o solstone

macos.settings.alreadypaired = já pareado ✓

macos.settings.alsochecksafarichromeedgeandbrave = verificar também o Safari, o Chrome, o Edge e o Brave

macos.settings.audioprocessing = processamento de áudio

macos.settings.bankcom = bank.com

macos.settings.boostmicrophoneinputlevelchangestakeeffect = aumente o nível de entrada do microfone. as alterações valem na hora.

macos.settings.browseraddresses = endereços do navegador

macos.settings.browseraddressesareunavailable = os endereços do navegador estão indisponíveis

macos.settings.checkedonfirefox157settoenglish = verificado no Firefox 157 em inglês. uma atualização do navegador ou outro idioma pode mudar um título, e então uma janela privada ali pode chegar ao seu diário. uma página pode terminar o próprio título do jeito que o Firefox marca uma janela privada, e então uma janela comum do Firefox que a mostra também fica de fora. Safari, Chrome, Edge e Brave não mostram o modo privado nesse título. a opção abaixo os verifica de outro jeito. os outros navegadores não são reconhecidos, então as janelas privadas deles chegam ao seu diário. para deixar toda janela de um navegador de fora do seu diário, adicione esse navegador aos apps que ficam de fora, acima.

macos.settings.chooseanopenapp = escolher um app aberto…

macos.settings.connect = conectar

macos.settings.connectajournaltoopenhistory = conecte um diário para abrir o histórico.

macos.settings.currentlyopenapps = apps abertos agora

macos.settings.currentlyusing = em uso agora

macos.settings.debug = depuração

macos.settings.deliveredquietlytonotificationcenterturnonbannersandsoundifyouwantthemonscreen = entregues em silêncio na Central de Notificações. ative os banners e o som se quiser vê-las na tela.

macos.settings.details = detalhes

macos.settings.disconnect = desconectar

macos.settings.disconnected = desconectado

macos.settings.disconnectthismacfromyourjournalkeeps = desconectar este mac de { $value }? o seu diário mantém tudo. você pode parear de novo quando quiser.

macos.settings.foundyourjournalonthismac = seu diário encontrado neste mac

macos.settings.gain = ganho

macos.settings.general = geral

macos.settings.grantaccesstoseeopenapps = permitir acesso para ver os apps abertos

macos.settings.hidewindowswhosetitlecontainsthesekeywords = oculte janelas cujo título contém estas palavras-chave.

macos.settings.history = histórico

macos.settings.historyisntreadyinthisjournalyet = o histórico ainda não está pronto neste diário.

macos.settings.iconstates = estados do ícone

macos.settings.ifiphonemirroringisonmacosmayalsomirroralertsfromyouriphone = se o Espelhamento do iPhone estiver ativado, o macos também pode espelhar alertas do seu iPhone.

macos.settings.ifitconnectsagainitcomesback = se conectar de novo, volta ao padrão. para manter desativado, desative em vez de remover.

macos.settings.ifsolstoneisoninsystemsettings = se o solstone estiver ativado nos Ajustes do Sistema e reabrir não resolver, remova o solstone dessa lista com o botão de menos, depois desative e ative esta opção de novo.

macos.settings.keepactivityonwhilepaused = manter a atividade ativada durante a pausa

macos.settings.keepconfirmedsegmentsfordebugging = manter segmentos confirmados para depuração

macos.settings.keepprivatewindowsoutofyourjournal = deixar janelas privadas de fora do seu diário: Firefox em inglês

macos.settings.keepssolstonerunninglocallybutstopssending = mantém o solstone em execução neste mac, mas para de enviar ao seu diário

macos.settings.keptonthismac = guardado neste mac

macos.settings.key = chave

macos.settings.leaveout = deixar de fora

macos.settings.localaddressnameportorhttps = endereço local, nome:porta ou https://...

macos.settings.lookingforyourjournalonthismac = procurando o seu diário neste mac

macos.settings.macosisblockingalertshistorystayshere = o macos está bloqueando os alertas. o histórico fica aqui.

macos.settings.macosisblockingtheseyoucanturn = o macOS está bloqueando isto. você pode ativar de novo quando quiser.

macos.settings.mb = { $used } MB

macos.settings.mb2 = { $storageusedmb } MB

macos.settings.microphonegain = ganho do microfone

macos.settings.microphonepriority = prioridade do microfone

macos.settings.mubi = mubi

macos.settings.n1minutesegments = segmentos de 1 minuto

macos.settings.needahandreach = precisa de ajuda? fale com a gente. ajudamos com prazer.

macos.settings.noappsexcluded = nenhum app fica de fora

macos.settings.nopatternsadded = nenhum padrão adicionado

macos.settings.notconfigured = não configurado

macos.settings.nothingavailablerightnow = nada disponível agora

macos.settings.nothingmovedyourjournalwasalwayshere = nada foi movido. seu diário sempre esteve aqui. você o reconhece pela marca dele.

macos.settings.notificationhistory = histórico de notificações

macos.settings.notificationhistoryisntreadyinyourjournalyetupdateyourjournaltoopenithere = o histórico de notificações ainda não está pronto no seu diário. atualize o seu diário para abri-lo aqui.

macos.settings.notifications = notificações

macos.settings.notificationsareoffinmacossystemsettingsopensystemsettingsnotificationssolstonetoallowthem = as notificações estão desativadas nos Ajustes do Sistema do macos. abra Ajustes do Sistema > Notificações > solstone para permiti-las.

macos.settings.notificationsareonforthismac = as notificações estão ativadas neste mac.

macos.settings.notificationsareturnedoffforsolstone = as notificações estão desativadas para o solstone

macos.settings.notificationsonthismac = notificações neste mac

macos.settings.nowebsitesleftout = nenhum site de fora

macos.settings.onsolstonecanreadthesebrowserswindow = ativado: o solstone consegue ler os títulos das janelas destes navegadores, então as janelas privadas deles ficam de fora do seu diário.

macos.settings.openinfinder = abrir no Finder

macos.settings.openmacossystemsettings = abrir Ajustes do Sistema

macos.settings.opennotificationhistory = abrir o histórico de notificações

macos.settings.opennotificationsettings = abrir ajustes de notificações

macos.settings.opensystemsettings = abrir Ajustes do Sistema

macos.settings.openyourjournaltoreadpastandunreadnotifications = abra o seu diário para ler notificações antigas e não lidas.

macos.settings.pairajournalfirsttoreadnotificationhistory = pareie um diário primeiro para ler o histórico de notificações.

macos.settings.paired = pareado ✓

macos.settings.pairing = pareamento

macos.settings.pairinglink = link de pareamento

macos.settings.pairtoajournalonanotherdevice = parear com um diário em outro dispositivo

macos.settings.pairtoanotherjournal = parear com outro diário

macos.settings.pastekeyfromyourjournal = cole a chave do seu diário

macos.settings.pausesync = pausar a sincronização

macos.settings.preservedsegments = segmentos preservados

macos.settings.privatebrowsing = navegação privada

macos.settings.protectedvideo = vídeo protegido

macos.settings.readsthewindowtitleandmatchesprivate = lê o título da janela e reconhece janelas privadas no Firefox em inglês. Safari, Chrome, Edge e Brave não mostram o modo privado nesse título. a opção abaixo os verifica de outro jeito. os outros navegadores não são reconhecidos, então as janelas privadas deles chegam ao seu diário. para deixar toda janela de um navegador de fora do seu diário, adicione esse navegador aos apps que ficam de fora.

macos.settings.recheckalldaysincludingpreviouslysynced = reverificar todos os dias, inclusive os já sincronizados

macos.settings.redditfacebooketc = reddit, facebook, etc.

macos.settings.removeapp = remover app

macos.settings.removepattern = remover padrão

macos.settings.resyncall = sincronizar tudo de novo

macos.settings.safari = Safari

macos.settings.segmentsarekeptonthismacuntil = os segmentos ficam neste mac até o seu diário voltar

macos.settings.sendtestnotification = enviar notificação de teste

macos.settings.setupguidesolstoneappinstall = guia de configuração: solstone.app/install

macos.settings.silencesbackgroundmusicwhennobodystalking = silencia a música de fundo quando ninguém está falando

macos.settings.stopleavingout = parar de deixar de fora

macos.settings.storagefolder = pasta de armazenamento

macos.settings.storagesettings = configurações de armazenamento →

macos.settings.strongerboostcanpickupmorebackground = um aumento maior pode pegar mais ruído de fundo em salas silenciosas.

macos.settings.supportsolstoneapp = support@solstone.app

macos.settings.switch = trocar

macos.settings.switched = trocado ✓

macos.settings.sync = sincronização

macos.settings.systemsettings = Ajustes do Sistema

macos.settings.systemsettingsnotificationssolstone = Ajustes do Sistema → Notificações → solstone

macos.settings.testconnection = testar conexão

macos.settings.testrequestedforthismac = teste pedido para este mac.

macos.settings.theirprivatewindowsreachyourjournal = as janelas privadas deles chegam ao seu diário.

macos.settings.thisissolstoneformacosthesolstone = este é o app solstone para mac.{ $ws }o app solstone recebe o que você compartilha com ele, e tudo isso entra no seu diário.{ $ws }instalado em: { $value }{ $ws }arquivos: { $path }{ $ws }registros: { $cmd } show { $flag } '{ $value2 }' { $flag2 } { $span }{ $ws }endereço do seu diário: { $value3 }{ $ws2 }se a recepção não estiver em execução, confira o início.{ $ws }se não estiver sincronizando, confira o seu diário.{ $ws }código-fonte: { $url }

macos.settings.thisjournaldoesnthavehistoryyet = este diário ainda não tem histórico.

macos.settings.thislinkisforadifferentjournal = este link é de outro diário. trocar para ele?

macos.settings.thisreadsthewindowtitleandkeeps = isto lê o título da janela e deixa as janelas privadas do Firefox de fora do seu diário. uma janela nova do Firefox fica de fora do seu diário por um momento, enquanto é verificada.

macos.settings.titlepatterns = padrões de título

macos.settings.tryagain = tentar novamente

macos.settings.turnonbanners = ativar banners

macos.settings.turnonbannersandsound = ativar banners e som

macos.settings.unlockthismactoopenit = desbloqueie este mac para abrir.

macos.settings.unsyncedsegmentsareneverdeleted = segmentos não sincronizados nunca são excluídos.

macos.settings.updateyourjournaltoreadnotificationhistory = atualize o seu diário para ler o histórico de notificações.

macos.settings.use1minutesegmentsinsteadof5 = usar segmentos de 1 minuto em vez de 5, para teste

macos.settings.viewstatus = ver estado →

macos.settings.wantsolstonesnotestoshowup = quer que as notas do solstone apareçam com um banner e som?

macos.settings.websitesyouleaveout = sites que você deixa de fora

macos.settings.whenonsegmentsyourjournalhasconfirmed = quando ativado, os segmentos que o seu diário confirmou são movidos para uma pasta separada neste mac, em vez de removidos. eles se acumulam até você excluí-los por conta própria.

macos.settings.where = onde

macos.settings.windowsfromtheseappsarealwaysexcluded = as janelas destes apps ficam sempre de fora.

macos.settings.windowtitlesareunavailable = os títulos das janelas estão indisponíveis

macos.settings.workingwithacodingagenthandit = trabalhando com um agente de programação? passe este contexto para ele.

macos.settings.x = { $value }x

macos.settings.youcanrevieworrevoketheseanytime = você pode revisar ou revogar estas quando quiser em

macos.settings.yourjournalisgettingitsownapp = o seu diário está ganhando um app próprio

macos.settings.yourjournalisntreachablerightnowyourlocalalertpreferencebelowisstillsaved = o seu diário não está acessível agora. a preferência local de alerta abaixo continua salva.

macos.settings.yourmemoriesaresentonlytoyour = as suas lembranças são enviadas só ao diário que você configurou. nada mais, para nenhum outro lugar.

macos.setup.downloadfailed = falha ao baixar.

macos.setup.downloadprogressisntavailable = o progresso do download não está disponível.

macos.setup.localthinking = pensamento local

macos.setup.n15minutes = 15 minutos

macos.setup.n1hour = 1 hora

macos.setup.n30minutes = 30 minutos

macos.setup.notstarted = não iniciado

macos.setup.of = { $done } de { $totalstr }

macos.setup.orpairtoajournalonanother = ou parear com um diário em outro dispositivo

macos.setup.pairinglinkplaceholder = cole o link de pareamento

macos.setup.speechrecognition = reconhecimento de fala

macos.setup.thesolstoneappisalreadyconnectedto = o app solstone já está conectado a um diário.

macos.setup.thesolstoneappisalreadyfinishinganother = o app solstone já está terminando outra configuração.

macos.setup.untiliresume = até eu retomar

macos.setupdownloadpresentation.cancelled = cancelado

macos.shared.sa12 = { $count ->
    [one] de { $count } outro dispositivo
    [many] de { $count } de outros dispositivos
   *[other] de { $count } outros dispositivos
}

macos.shared.sa3 = { $device } · { $state } · { $relative }

macos.shared.sa3state = { $device } · { $state }

macos.shared.sa3time = { $device } · { $relative }

macos.shared.sa4 = { $detail } · { $state } · { $relative }

macos.shared.sa4state = { $detail } · { $state }

macos.shared.sa4statetime = { $state } · { $relative }

macos.shared.sa4time = { $detail } · { $relative }

macos.shared.sa5 = também em

macos.solstonecaptureapp.settings = configurações…

macos.solstonelogsubsystem.anotherpartofsolstone = outra parte do solstone

macos.solstonelogsubsystem.thehelperthatkeepsthemrunning = o auxiliar que os mantém em execução

macos.solstonelogsubsystem.theprivatenetwork = a rede privada

macos.sources.statuson = ativado · { $sources }

macos.sources.statuspaused = em pausa · { $sources }

macos.statushealthsummary.nothingislostsyncresumeswhenitsback = nada se perde · a sincronização volta quando ele retornar

macos.statushealthsummary.nothingisreachingyourjournalyet = nada chega ao seu diário ainda

macos.statushealthsummary.paused = em pausa ·{ $slot0 }{ $value0 }

macos.statushealthsummary.retryingthelastupload = tentando de novo o último envio

macos.statushealthsummary.segmentwaiting.plural = { $count ->
    [one] { $count } segmento aguardando
    [many] { $count } de segmentos aguardando
   *[other] { $count } segmentos aguardando
}

macos.statushealthsummary.segmentwaitinghere.plural = { $count ->
    [one] { $count } segmento aguardando aqui
    [many] { $count } de segmentos aguardando aqui
   *[other] { $count } segmentos aguardando aqui
}

macos.statushealthsummary.segmentwaitingherekeptonthismacuntilyourjourn.plural = { $count ->
    [one] { $count } segmento aguardando aqui · guardado neste mac até o seu diário poder ler aquele dia
    [many] { $count } de segmentos aguardando aqui · guardados neste mac até o seu diário poder ler aquele dia
   *[other] { $count } segmentos aguardando aqui · guardados neste mac até o seu diário poder ler aquele dia
}

macos.statushealthsummary.segmentwaitingherenothingislostsyncresumeswhe.plural = { $count ->
    [one] { $count } segmento aguardando aqui · nada se perde, a sincronização volta quando ele retornar
    [many] { $count } de segmentos aguardando aqui · nada se perde, a sincronização volta quando ele retornar
   *[other] { $count } segmentos aguardando aqui · nada se perde, a sincronização volta quando ele retornar
}

macos.statushealthsummary.syncedto = sincronizado com{ $slot0 }{ $value0 }

macos.statushealthsummary.syncresumesonceyourjournalcanreadthatday = a sincronização volta quando o seu diário puder ler aquele dia

macos.statushealthsummary.syncresumeswhenthejournalconnectionisready = a sincronização volta quando a conexão com o diário estiver pronta

macos.statushealthsummary.yourjournalisfine = o seu diário está bem

macos.storage.nextsave = próximo salvamento em { $minutes }:{ $seconds }

macos.terminal.heldsegments = { $count ->
    [one] { $count } segmento antigo não pôde ser enviado e ficou neste mac
    [many] { $count } de segmentos antigos não puderam ser enviados e ficaram neste mac
   *[other] { $count } segmentos antigos não puderam ser enviados e ficaram neste mac
}

macos.terminal.helperfailed = a recepção do terminal parou e não conseguiu recomeçar sozinha.

macos.terminal.movefailed = não foi possível trazer para cá o solstone for tmux agora. tente novamente.

macos.terminal.moveoldapp = trazer para cá o solstone for tmux

macos.terminal.reason.differentjournal = outro diário

macos.terminal.reason.forbidden = o diário não permitiu

macos.terminal.reason.httpstatus = o diário devolveu um erro

macos.terminal.reason.journaltooold = o diário está antigo demais

macos.terminal.reason.nooldpairing = nenhum pareamento antigo encontrado

macos.terminal.reason.operationconflict = conflito a verificar

macos.terminal.reason.other = vai tentar novamente

macos.terminal.reason.paireddevicenotfound = o pareamento antigo não foi encontrado

macos.terminal.reason.protocolunsupported = o diário precisa de atualização

macos.terminal.reason.replayforbidden = já usado

macos.terminal.reason.requestinvalid = solicitação não aceita

macos.terminal.reason.selfreplacement = o mesmo pareamento

macos.terminal.reason.targetconflict = já substituído

macos.terminal.reason.unknown = motivo indisponível

macos.terminal.unreadable = não foi possível ler o registro feito ao trazer para cá o solstone for tmux. fale com o suporte e não o exclua.

macos.terminaltakeover.journalunreachable = diário inacessível

macos.ui.accessibility = Acessibilidade

macos.ui.addresses = endereços

macos.ui.addthesolstoneextension = adicione a extensão solstone a um navegador neste mac. o que você compartilha entra no seu diário.

macos.ui.always = sempre

macos.ui.browsers = navegadores

macos.ui.cantbesent.native.plural = { $count ->
    [one] { $count } segmento não pode ser enviado
    [many] { $count } de segmentos não podem ser enviados
   *[other] { $count } segmentos não podem ser enviados
}

macos.ui.checking = verificando

macos.ui.choose = escolher

macos.ui.chooseyourobsidianvault = escolher o seu cofre do Obsidian

macos.ui.claimednotverified = declarado, não verificado

macos.ui.clear = limpar

macos.ui.configured = configurado

macos.ui.connecting = conectando

macos.ui.couldntopenyour = não foi possível abrir o seu diário no seu navegador. tente novamente.

macos.ui.devicecontrolanddata = Controle do Dispositivo e Acesso a Dados

macos.ui.systemappprotectionoverride = "Ignorar Proteção do Sistema e dos Apps"

macos.ui.diagnostics = diagnósticos

macos.ui.discarded = descartado

macos.ui.error = erro

macos.ui.finish = concluir

macos.ui.fromanotherdevice = de outro dispositivo

macos.ui.granted = permitido

macos.ui.howthisworks = como isso funciona

macos.ui.installed = instalado

macos.ui.lastupdated = , atualizado pela última vez { $value }

macos.ui.linked = vinculado

macos.ui.macoshasofffor = a opção { $value } está desativada no macOS para o solstone.

macos.ui.moveit = mover

macos.ui.movesolstonefortmux = trazer para cá o solstone for tmux?

macos.ui.movingsolstonefortmux = trazendo para cá o solstone for tmux

macos.ui.newterminalhistoryfrom = histórico novo do terminal a partir daqui, e o que já está no seu diário continua lá ({ $reason })

macos.ui.noidentitypresented = nenhuma identidade apresentada

macos.ui.notchanged = sem alteração

macos.ui.nothingthismachas = nada do que este mac guardou foi para aquele diário por este link. você pode ter colado o link errado, ou algo não está certo. tente novamente, ou fale com a gente, que a gente ajuda.

macos.ui.obsidian = Obsidian

macos.ui.obsidianison = Obsidian ativado · { $vaultname }

macos.ui.obsidianison2 = Obsidian ativado

macos.ui.obsidianispausedyour = o Obsidian está em pausa. as suas notas aguardam neste mac.

macos.ui.obsidianneedsattention = o Obsidian precisa de atenção

macos.ui.ok = ok

macos.ui.pairthisappwith = parear este app com o seu diário

macos.ui.partofthisvault = parte deste cofre não pode ser lida. o resto do cofre continua entrando no seu diário.

macos.ui.paused = em pausa

macos.ui.pausedoreverysource = em pausa, ou todas as fontes desativadas

macos.ui.problem = problema: { $value }

macos.ui.relay = retransmissor

macos.ui.repair = reparar

macos.ui.repaired = reparado

macos.ui.screenpausedforwebsites = tela em pausa para sites que você deixou de fora

macos.ui.solstonefortmuxis = o solstone for tmux ainda está instalado neste mac, então o terminal fica desativado por enquanto.

macos.ui.solstonefortmuxis2 = o solstone for tmux ainda está em execução.

macos.ui.solstoneisalreadyrunning = o solstone já está em execução. procure na barra de menus.

macos.ui.solstoneistheapp = o solstone é o app na barra de menus, e não tem comandos para executar aqui.{ $ws }para abrir: open -a solstone{ $ws }para comandos do diário, escolha "abrir o terminal de administrador" no menu do app do diário.

macos.ui.somenotescouldnt = algumas notas não conseguiram entrar no seu diário. o app solstone tenta novamente na próxima vez que reiniciar.

macos.ui.somethingansweredinsteadof = algo respondeu no lugar do seu diário

macos.ui.somethingansweredthismac = algo respondeu a este mac pelo retransmissor, e não é o diário com que este mac está pareado. isto é menos certo do que uma conexão direta.

macos.ui.somethingansweredthismac2 = algo respondeu a este mac em { $address }, e não é o diário com que este mac está pareado. pode ser outro dispositivo usando esse endereço agora, ou o seu diário, se a identidade dele foi redefinida. se a marca em "o que respondeu" coincidir com a que o seu diário mostra agora, pareie este mac de novo.

macos.ui.somethingsolstonefortmux = não foi possível ler algo que o solstone for tmux deixou.

macos.ui.starting = iniciando…

macos.ui.takesinyourtmux = recebe as suas sessões do tmux, e tudo isso entra no seu diário. precisa do tmux neste mac e funciona em qualquer sessão de terminal, inclusive quando você acessa este mac por SSH.

macos.ui.terminal = terminal

macos.ui.terminalpaused = terminal: em pausa

macos.ui.terminalrunning = terminal: em execução

macos.ui.terminalstoppedbyan = terminal: parado por um erro, reiniciando

macos.ui.terminaltmuxisnt = terminal: o tmux não está instalado

macos.ui.thatfolderisnt = essa pasta não é um cofre do Obsidian, então nada foi enviado.

macos.ui.thecheckofyour = a verificação da marca do seu diário não terminou. isso não significa que as marcas sejam diferentes.

macos.ui.thejournalrunningon = o app solstone não conseguiu confirmar que este diário é seu.

macos.ui.therecordofmoving = não é possível ler o registro feito ao trazer para cá o solstone for tmux: { $path }. fale com o suporte e não o exclua.

macos.ui.thesolstoneappcan = o app solstone não consegue ler este cofre. confira se a pasta ainda está lá, e o acesso a ela nos Ajustes do Sistema, em Privacidade e Segurança.

macos.ui.thesolstoneappcouldn = o app solstone não conseguiu ler essa pasta. confira o acesso a ela nos Ajustes do Sistema, em Privacidade e Segurança.

macos.ui.thesolstoneapptakes = o app solstone recebe as notas de um cofre neste mac. todas entram no seu diário, e depois cada uma conforme muda. o seu cofre continua como está.

macos.ui.thesolstoneextensionshows = a extensão solstone mostra os mesmos ícones na barra de ferramentas do navegador, para o que você compartilha desse navegador.

macos.ui.thesolstoneextensionworks = a extensão solstone funciona no Chrome, no Edge, no Firefox e no Safari.

macos.ui.thesolstonefortmux = o item de abrir ao entrar do solstone for tmux neste mac não foi instalado pelo solstone, então nada foi alterado.

macos.ui.thisappisnt = este app ainda não está pareado, então nada entra no seu diário até você pareá-lo.

macos.ui.thisfoldersname = o nome desta pasta não pode ser usado. renomeie e tente novamente.

macos.ui.thismovessolstonefor = isto traz para dentro deste app o solstone for tmux, e o solstone for tmux é encerrado de vez. o que ele ainda tem aguardando entra no seu diário por este app, e o que não puder ser enviado fica neste mac.

macos.ui.thisneedsattentionplease = isto precisa de atenção: fale com o suporte

macos.ui.turningthisoffremoves = desativar isto não remove nada do seu diário.

macos.ui.turnoff = desativar

macos.ui.unknownjournalseenat = diário desconhecido visto em { $address }

macos.ui.unknownjournalseenthrough = diário desconhecido visto por meio do retransmissor

macos.ui.vaultsonthismac = cofres neste mac

macos.ui.viewdetails = ver detalhes

macos.ui.waiting = aguardando: { $answer }

macos.ui.waitingforajournal = aguardando uma atualização do diário. as suas notas aguardam neste mac.

macos.ui.whatanswered = o que respondeu

macos.ui.yourcurrentpairingstays = o seu pareamento atual continua em uso. nada do que este mac guardou foi para aquele diário por este link.

macos.ui.yourjournalalreadyhas = o seu diário já tem um cofre chamado { $vault } { $from }{ $when }. se você continuar, as alterações dos dois dispositivos entram no seu diário.

macos.updatestabview.unknown = desconhecido

macos.upload.invalidurl = URL inválida

macos.upload.notconfigured = Não configurado

macos.uploadclient.cantreachyourjournalatthisaddresscheckthatits = não é possível conectar ao seu diário neste endereço. confira se ele está em execução e acessível.

macos.uploadclient.connectiontimedout = Tempo de conexão esgotado

macos.uploadclient.couldntpreparefilesforupload = não foi possível preparar os arquivos para enviar

macos.uploadclient.invalidjournalresponse = resposta inválida do diário

macos.uploadclient.journalerror = erro do diário ({ $value0 })

macos.uploadclient.journalnotfound = diário não encontrado

macos.uploadclient.nofilestoupload = Nenhum arquivo para enviar

macos.uploadclient.nointernetconnection = Sem conexão com a internet

macos.uploadclient.uploadexceedsjournallimits = o envio passa dos limites do diário

macos.webtile.bar.more = mais opções

macos.webtile.bar.reload = recarregar

macos.webtile.busy = há tiles demais abertos no seu diário. feche um que você não esteja usando, ou tente novamente mais tarde.

macos.webtile.cantopen = este tile não pode abrir agora. tente novamente em instantes.

macos.webtile.closed = este tile fechou. abra de novo no início, se ainda estiver lá.

macos.webtile.menu.manage = gerenciar nos tiles

macos.webtile.menu.reload = recarregar o tile

macos.webtile.offline = seu diário não está acessível agora. reconecte para abrir este tile.

macos.copy.requestsendedearlycount = { $count ->
    [one] seu diário encerrou { $count } solicitação antes da hora · última { $last }
    [many] seu diário encerrou { $count } de solicitações antes da hora · última { $last }
   *[other] seu diário encerrou { $count } solicitações antes da hora · última { $last }
    }

macos.copy.requeststurnedawaycount = { $count ->
    [one] seu diário recusou { $count } solicitação no limite · última { $last }
    [many] seu diário recusou { $count } de solicitações no limite · última { $last }
   *[other] seu diário recusou { $count } solicitações no limite · última { $last }
    }

macos.desktopshellmodel.confirmmarkcount = { $count ->
    [one] confirmar a marca · { $count } aguardando
    [many] confirmar a marca · { $count } aguardando
   *[other] confirmar a marca · { $count } aguardando
    }

macos.desktopshellmodel.offlinecount = { $count ->
    [one] offline · { $count } aguardando
    [many] offline · { $count } aguardando
   *[other] offline · { $count } aguardando
    }

macos.desktopshellmodel.pairagaincount = { $count ->
    [one] parear de novo · { $count } aguardando
    [many] parear de novo · { $count } aguardando
   *[other] parear de novo · { $count } aguardando
    }

macos.desktopshellmodel.syncingcount = { $count ->
    [one] { $count } sincronizando
    [many] { $count } sincronizando
   *[other] { $count } sincronizando
    }

macos.desktopshellmodel.syncpausedcount = { $count ->
    [one] sincronização em pausa · { $count } aguardando
    [many] sincronização em pausa · { $count } aguardando
   *[other] sincronização em pausa · { $count } aguardando
    }

macos.desktopshellmodel.waitingcount = { $count ->
    [one] { $count } aguardando
    [many] { $count } aguardando
   *[other] { $count } aguardando
    }

macos.folders.oncount = { $count ->
    [one] { $count } ativada
    [many] { $count } ativadas
   *[other] { $count } ativadas
    }

macos.folders.pageprogresscount = { $count ->
    [one] { $done } de { $count } item no seu diário
    [many] { $done } de { $count } de itens no seu diário
   *[other] { $done } de { $count } itens no seu diário
    }

macos.folders.pausedcount = { $count ->
    [one] { $count } em pausa
    [many] { $count } em pausa
   *[other] { $count } em pausa
    }

macos.folders.tileprogresscount = { $count ->
    [one] { $folder } · { $count } de { $total } no seu diário
    [many] { $folder } · { $count } de { $total } no seu diário
   *[other] { $folder } · { $count } de { $total } no seu diário
    }

macos.folders.waitingcount = { $count ->
    [one] { $count } aguardando sincronizar
    [many] { $count } aguardando sincronizar
   *[other] { $count } aguardando sincronizar
    }

macos.folders.waitingfoldercount = { $count ->
    [one] { $folder } · { $count } aguardando sincronizar
    [many] { $folder } · { $count } aguardando sincronizar
   *[other] { $folder } · { $count } aguardando sincronizar
    }

macos.pairingcoordinator.pairinglinkbytecount = { $count ->
    [one] o tamanho dos dados do link de pareamento é inválido: { $count } byte
    [many] o tamanho dos dados do link de pareamento é inválido: { $count } de bytes
   *[other] o tamanho dos dados do link de pareamento é inválido: { $count } bytes
    }

macos.photos.page.progresscount = { $count ->
    [one] { $done } de { $total } foto verificada
    [many] { $done } de { $total } de fotos verificadas
   *[other] { $done } de { $total } fotos verificadas
    }

macos.photos.page.scanning.progresscount = { $count ->
    [one] analisando { $checked } de { $total } item… só detalhes, nenhuma foto foi importada ainda.
    [many] analisando { $checked } de { $total } de itens… só detalhes, nenhuma foto foi importada ainda.
   *[other] analisando { $checked } de { $total } itens… só detalhes, nenhuma foto foi importada ainda.
    }

macos.photos.tile.progresscount = { $count ->
    [one] { $done } de { $total } verificada
    [many] { $done } de { $total } verificadas
   *[other] { $done } de { $total } verificadas
    }

macos.statushealthsummary.morewaitingcount = { $count ->
    [one] mais { $count } aguardando
    [many] mais { $count } aguardando
   *[other] mais { $count } aguardando
    }

macos.ui.notesprogresscount = { $count ->
    [one] { $done } de { $count } nota no seu diário
    [many] { $done } de { $count } de notas no seu diário
   *[other] { $done } de { $count } notas no seu diário
    }

macos.ui.notonthismaccount = { $count ->
    [one] { $count } ainda não está neste mac
    [many] { $count } ainda não estão neste mac
   *[other] { $count } ainda não estão neste mac
    }

macos.ui.toolargecount = { $count ->
    [one] { $count } acima de 4 MB, não enviada
    [many] { $count } acima de 4 MB, não enviadas
   *[other] { $count } acima de 4 MB, não enviadas
    }

macos.ui.waitingtosynccount = { $count ->
    [one] { $count } aguardando sincronizar
    [many] { $count } aguardando sincronizar
   *[other] { $count } aguardando sincronizar
    }

macos.folders.overlapfact.folder = se sobrepõe à sua pasta { $name }.

macos.folders.overlapfact.obsidian = se sobrepõe ao seu cofre do Obsidian ({ $name }).

macos.folders.overlapfact.screenshots = se sobrepõe à sua pasta de capturas de tela ({ $name }).

macos.folders.overlapheading.folder = esta pasta se sobrepõe à sua pasta { $name }.

macos.folders.overlapheading.obsidian = esta pasta se sobrepõe ao seu cofre do Obsidian ({ $name }).

macos.folders.overlapheading.screenshots = esta pasta se sobrepõe à sua pasta de capturas de tela ({ $name }).

macos.copy.pairingjournalupdate = este mac continua pareado. atualize seu diário no computador em que ele roda. depois, abra a página de rede no seu diário e verifique se a rede privada está ativada.

macos.desktopstatuspane.delete = excluir

macos.accessibility.deleteitem = excluir { $name }

macos.desktopshellmodel.goodlateafternoon = boa tarde

macos.copy.errorsavesourceretrying = não foi possível salvar sua última alteração em { $source }. o app solstone vai continuar tentando automaticamente.

macos.settings.ifbrowsersareallowedinsystemsettings = se estes navegadores já estiverem permitidos nos Ajustes do Sistema e reabrir não ajudar, remova o solstone dessa lista e depois desative e ative esta opção de novo.

macos.folders.software.confirmaction = importá-los

macos.folders.software.confirmbody = tudo o que estiver dentro deles e corresponder aos tipos e ao intervalo que você escolheu vai para o seu diário. podem ser milhares de arquivos, e eles continuam lá se você desativar isto depois.

macos.folders.software.confirmtitle = importar pacotes de software?

macos.folders.software.heading = pacotes de software

macos.folders.software.leftout = pacotes de software deixados de fora

macos.folders.software.offnote = kits de ferramentas, bibliotecas de código e saída de compilação geralmente não são trabalho seu, então ficam de fora, a menos que você ative isto.

macos.folders.software.onnote = kits de ferramentas, bibliotecas de código e saída de compilação também entram, mas só o que corresponde aos tipos e ao intervalo que você escolheu.

macos.folders.software.showall = mostrar todos os { $count }

macos.folders.software.staysnote = o que já está no seu diário continua lá.

macos.folders.software.toggle = importar pacotes de software

macos.companion.accessibility.add.detail = adicione seus navegadores e escolha "Sempre" em vez de "Perguntar Primeiro".

macos.companion.accessibility.add.title = clique em +, escolha o solstone e depois "Escolher Apps"

macos.companion.accessibility.allowed.title = o acesso aos navegadores está permitido

macos.companion.accessibility.browsers.detail = clique em ⓘ ao lado do solstone, adicione os navegadores que faltam e escolha "Sempre" em vez de "Perguntar Primeiro".

macos.companion.accessibility.browsers.title = defina { $browsers } como "Sempre"

macos.companion.accessibility.drag.detail = ative o solstone se ele já estiver em { $list }, ou solte-o lá.

macos.companion.accessibility.drag.title = arraste o solstone para a lista acima

macos.companion.accessibility.legacy.allowed.title = o acesso a { $list } está permitido

macos.companion.automation.title = ative Notas abaixo do solstone

macos.companion.back = voltar para o solstone

macos.companion.browser.allowed.a11y = { $browser }, permitido

macos.companion.browser.pending.a11y = { $browser }, ainda não permitido

macos.companion.continue.detail = volte para o solstone para continuar.

macos.companion.copyapppath = copiar caminho do app

macos.companion.copyapppath.hint = no seletor de apps, pressione ⇧⌘G e cole.

macos.companion.dragchip.a11y = arraste o solstone para a lista acima

macos.companion.dragchip.hint = arraste para cima

macos.companion.files.title = ative as pastas que você quer abaixo do solstone

macos.companion.mic.allowed.title = o acesso ao microfone está permitido

macos.companion.mic.title = ative o solstone em Microfone

macos.companion.photos.allowed.title = o acesso às fotos está permitido

macos.companion.photos.title = permita o Acesso Total para o solstone em Fotos

macos.companion.reopensolstone = reabrir o solstone

macos.companion.returntosolstone = voltar para o solstone

macos.companion.screen.allowed.detail = reabra o solstone para que o que está na sua tela possa entrar no seu diário.

macos.companion.screen.allowed.title = a gravação da tela está permitida

macos.companion.screen.drag.detail = ative o solstone se ele já estiver em Gravação do Áudio do Sistema e da Tela, ou solte-o lá.

macos.companion.screen.drag.title = arraste o solstone para a lista superior

macos.companion.screen.picker.detail = use o + superior se o solstone ainda não estiver na lista.

macos.companion.screen.picker.title = ative o solstone na lista superior

macos.companion.systemaudio.allowed.title = o acesso ao som do computador está permitido

macos.companion.systemaudio.drag.detail = ative o solstone se ele já estiver em Apenas Gravação do Áudio do Sistema, ou solte-o lá.

macos.companion.systemaudio.drag.title = arraste o solstone para a lista inferior

macos.companion.systemaudio.picker.detail = use o + inferior se o solstone ainda não estiver na lista.

macos.companion.systemaudio.picker.title = ative o solstone na lista inferior

macos.copy.settingspermissionsenablesystemaudio = ativar o som do computador

macos.copy.settingspermissionssystemaudiodenied = o som do computador está desativado nos Ajustes do Sistema. permita o solstone em Apenas Gravação do Áudio do Sistema.

macos.copy.settingspermissionssystemaudioexplainer = permita o acesso para que o som que o seu mac reproduz possa entrar no seu diário.

macos.copy.setupaudioexplainer = seus microfones e o som do computador ficam desativados até você ativar. o que você ativa entra no seu diário.

macos.copy.setupaudioturnon = ativar o áudio

macos.desktopshellmodel.computersoundisoffforthesolstoneapp = o som do computador está desativado para o app solstone.

macos.desktopshellmodel.thesolstoneappneedscomputersoundaccess = o app solstone precisa de acesso ao som do computador.

macos.desktopshellmodel.withactivity = com atividade na tela

macos.local.createmenu = criar seu diário…

macos.local.home = dê um lar para as suas lembranças

macos.local.homeconnected = seu diário está conectado

macos.local.homefilling = suas lembranças estão entrando

macos.local.homeinvite = ative uma fonte quando quiser. o que entrar fica aguardando neste mac até você ter um diário.

macos.local.homeleft = { $count ->
    [one] ainda falta { $count } para entrar
    [many] ainda faltam { $count } para entrar
   *[other] ainda faltam { $count } para entrar
}

macos.local.homewaiting = { $count ->
    [one] { $count } lembrança está aguardando o seu diário
    [many] { $count } de lembranças estão aguardando o seu diário
   *[other] { $count } lembranças estão aguardando o seu diário
}

macos.local.homewaitingline = assim que seu diário estiver conectado, o que está aguardando entra. um diário que você criar aqui fica neste mac.

macos.companion.screen.allowed.detail.screenoff = reabra o solstone para que ele também possa pausar para sites de streaming. ele não vai começar a receber sua tela.
