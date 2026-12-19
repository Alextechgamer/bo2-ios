// Lobby membership comes from the guest's replicated party, never from a
// directory punch or a connection probe. A closed lobby stops sending updates.
- (void)stopUNCListing {
    if(_publisher)[self clearUNCNotice];
    if(_hostObserver)[NSNotificationCenter.defaultCenter removeObserver:_hostObserver];
    _hostObserver=nil;
    [_publisher stop];_publisher=nil;
    _hostPlaying=NO;_hostStarting=NO;_hostReturning=NO;_hostDeadline=0;
    if(!_gameEnded && _guestMenu){
        void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
        if(publish)publish(_onlineRequested?"I\tstatus\tREFRESH\nA\tsteam\tonline\n":"I\tstatus\tREFRESH\n");
    }
}
- (void)endUNCMatch {
    [self stopUNCListing];
    _hostTicket=nil;
    _hostName=nil;
    _hostPIN=nil;
    [self clearUNCHostForm];
}
// The host popup is drawn by the game's own menu (unc_mainmenu.lua, BO2HostLobby). This side keeps the choices: the
// lobby name, the access and the PIN. The PIN stays in memory here: it is never sent to the game, published, logged or
// saved. The menu sends short verbs, "bo2_unc_find hf:<form>:<n>:<verb>", and repeats each one until the form line it
// reads back acknowledges n: the game has a single command slot, and every publish replaces the whole snapshot.
static NSString *UNCCleanLobbyName(NSString *name) {
    NSMutableString *clean=[NSMutableString string];
    for (NSUInteger i=0;i<name.length;++i) {
        unichar c=[name characterAtIndex:i];
        if (c>=0x20 && c<=0x7e && c!='^') [clean appendFormat:@"%C",c];   // '^' is a colour code in the game's text
    }
    return clean;
}
- (NSString *)uncDefaultHostName {
    NSString *saved=BO2UNCValidatedHostName([NSUserDefaults.standardUserDefaults stringForKey:@"BO2UNCLastLobbyName"]);
    if (saved) return saved;
    NSString *player=_uncPlayerName.length?_uncPlayerName:@"iOS Player";
    return BO2UNCValidatedHostName([player stringByAppendingString:@"'s lobby"]) ?: @"UNC lobby";
}
// The form line: F, form number, last verb acknowledged, name, private (0/1), PIN set (0/1). Never the PIN itself.
- (void)publishUNCHostForm {
    if (!_hostFormTicket) return;
    NSString *data=[NSString stringWithFormat:@"F\t%@\t%ld\t%@\t%d\t%d\n%@",_hostFormTicket,(long)_hostFormAck,
        UNCCleanLobbyName(_hostDraftName?:@""),_hostDraftPrivate?1:0,_hostDraftPIN.length?1:0,
        _onlineRequested?@"A\tsteam\tonline\n":@""];
    void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
    if (publish) publish(data.UTF8String);
}
- (void)publishUNCHostDecision {
    NSString *event=[NSString stringWithFormat:@"H\t%@\t%@\n%@",_hostName?@"open":@"cancel",_hostTicket,
        _onlineRequested?@"A\tsteam\tonline\n":@""];
    void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
    if (publish) publish(event.UTF8String);
}
- (void)clearUNCHostForm {
    _hostFormTicket=nil;_hostDraftName=nil;_hostDraftPIN=nil;_hostDraftPrivate=NO;_hostFormAck=0;
}
- (void)beginUNCHostSetup:(NSString *)ticket {
    if (!ticket.length || ticket.length>12 ||
        [ticket rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location!=NSNotFound)
        return;
    // The menu repeats its request every 2 s until it reads the form. Its numbers start again after a match, so the same
    // number much later is a new request and needs a new form.
    static int64_t lastAsked;
    const BOOL repeated=NowMs()-lastAsked<10000;
    lastAsked=NowMs();
    if ([_hostFormTicket isEqual:ticket]) { [self publishUNCHostForm]; return; }
    if ([_hostTicket isEqual:ticket] && repeated) {
        if (!_publisher) [self publishUNCHostDecision];
        return;
    }
    [self endUNCMatch];
    _hostTicket=[ticket copy];
    _hostFormTicket=[ticket copy];
    _hostFormAck=0;
    _hostDraftName=[[self uncDefaultHostName] copy];
    _hostDraftPrivate=NO;_hostDraftPIN=nil;
    // A directory answer would replace the form line in the game's snapshot.
    [_menuRequest cancel];_menuRequest=nil;_findPopular=NO;
    [self publishUNCHostForm];
}
// One text field over the game (it has no keyboard of its own). The text is read once and the field cleared.
- (void)askUNCHostText:(NSString *)title message:(NSString *)message initial:(NSString *)initial pin:(BOOL)pin
                 check:(NSString *(^)(NSString *text))check accept:(void (^)(NSString *text))accept cancel:(void (^)(void))cancel {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field){
        field.text=initial;
        field.autocorrectionType=UITextAutocorrectionTypeNo;field.autocapitalizationType=UITextAutocapitalizationTypeNone;
        field.spellCheckingType=UITextSpellCheckingTypeNo;
        if (pin) {
            field.placeholder=@"4-digit PIN";field.secureTextEntry=YES;field.keyboardType=UIKeyboardTypeNumberPad;
            field.accessibilityIdentifier=@"unc-host-pin";
        } else {
            field.placeholder=@"Lobby name";field.clearButtonMode=UITextFieldViewModeWhileEditing;
            field.accessibilityIdentifier=@"unc-host-name";
        }
    }];
    __weak UIAlertController *weakAlert=alert;
    __weak typeof(self) weakSelf=self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action){
        UITextField *field=weakAlert.textFields.firstObject;field.text=nil;
        if (cancel) cancel();
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        UITextField *field=weakAlert.textFields.firstObject;
        NSString *text=[field.text copy];field.text=nil;
        NSString *problem=check(text);
        if (problem) {
            [weakSelf askUNCHostText:title message:problem initial:pin?nil:text pin:pin check:check accept:accept cancel:cancel];
            return;
        }
        accept(text);
    }]];
    UIViewController *top=self;
    while (top.presentedViewController) top=top.presentedViewController;
    [top presentViewController:alert animated:YES completion:nil];
}
- (void)askUNCHostName:(NSString *)ticket then:(void (^)(void))done {
    __weak typeof(self) weakSelf=self;
    [self askUNCHostText:@"Lobby name" message:@"1 to 31 characters. No backslash, double quote or semicolon." initial:_hostDraftName pin:NO
        check:^NSString *(NSString *text){ return BO2UNCHostValidationError(text,nil); }
        accept:^(NSString *text){
            typeof(self) owner=weakSelf;
            if (!owner || ![owner->_hostFormTicket isEqual:ticket]) return;
            owner->_hostDraftName=[BO2UNCValidatedHostName(text) copy];
            [owner publishUNCHostForm];
            if (done) done();
        }
        cancel:^{ [weakSelf publishUNCHostForm]; }];
}
// A PIN makes the lobby private. Without one it stays as it was.
- (void)askUNCHostPIN:(NSString *)ticket then:(void (^)(void))done {
    __weak typeof(self) weakSelf=self;
    [self askUNCHostText:@"Lobby PIN" message:@"Four digits. Players need them to join." initial:nil pin:YES
        check:^NSString *(NSString *text){ return BO2UNCPinValid(text)?nil:@"A PIN is exactly 4 digits."; }
        accept:^(NSString *text){
            typeof(self) owner=weakSelf;
            if (!owner || ![owner->_hostFormTicket isEqual:ticket]) return;
            owner->_hostDraftPIN=[text copy];
            owner->_hostDraftPrivate=YES;
            [owner publishUNCHostForm];
            if (done) done();
        }
        cancel:^{ [weakSelf publishUNCHostForm]; }];
}
// HOST LOBBY: the same answer as the old sheet gave, H open for this form.
- (void)finishUNCHostForm {
    NSString *ticket=_hostFormTicket;
    if (!ticket) return;
    __weak typeof(self) weakSelf=self;
    NSString *name=BO2UNCValidatedHostName(_hostDraftName);
    if (!name) { [self askUNCHostName:ticket then:^{ [weakSelf finishUNCHostForm]; }]; return; }
    if (_hostDraftPrivate && !BO2UNCPinValid(_hostDraftPIN)) { [self askUNCHostPIN:ticket then:^{ [weakSelf finishUNCHostForm]; }]; return; }
    _hostName=[name copy];
    _hostPIN=_hostDraftPrivate?[_hostDraftPIN copy]:nil;
    [NSUserDefaults.standardUserDefaults setObject:name forKey:@"BO2UNCLastLobbyName"];
    [self clearUNCHostForm];
    [self publishUNCHostDecision];
}
- (void)cancelUNCHostForm {
    _hostName=nil;_hostPIN=nil;
    [self clearUNCHostForm];
    [self publishUNCHostDecision];
}
// "<form>:<n>:<verb>" from the menu: name, pin, acc (access), go (HOST LOBBY) or no (CANCEL).
- (void)handleUNCHostForm:(NSString *)rest {
    NSArray<NSString *> *parts=[rest componentsSeparatedByString:@":"];
    if (parts.count!=3 || !parts[0].length || parts[0].length>12) return;
    NSString *ticket=parts[0],*verb=parts[2];
    const NSInteger seq=parts[1].integerValue;
    if (![_hostFormTicket isEqual:ticket]) {
        // An answer the menu missed: the form is over, so say how.
        if ([_hostTicket isEqual:ticket] && !_hostFormTicket && !_publisher) [self publishUNCHostDecision];
        return;
    }
    if (seq<=_hostFormAck) { [self publishUNCHostForm]; return; }
    _hostFormAck=seq;
    if ([verb isEqual:@"no"]) { [self cancelUNCHostForm]; return; }
    if ([verb isEqual:@"go"]) { [self publishUNCHostForm]; [self finishUNCHostForm]; return; }
    if ([verb isEqual:@"name"]) { [self publishUNCHostForm]; [self askUNCHostName:ticket then:nil]; return; }
    if ([verb isEqual:@"pin"]) { [self publishUNCHostForm]; [self askUNCHostPIN:ticket then:nil]; return; }
    if ([verb isEqual:@"acc"]) {
        if (_hostDraftPrivate) {
            _hostDraftPrivate=NO;_hostDraftPIN=nil;   // public again: the PIN goes
            [self publishUNCHostForm];
        } else {
            [self publishUNCHostForm];
            [self askUNCHostPIN:ticket then:nil];   // private needs a PIN; cancelled, the lobby stays public
        }
        return;
    }
    [self publishUNCHostForm];
}
- (void)receiveUNCParty:(NSString *)message {
    NSArray<NSString *> *fields=[message componentsSeparatedByString:@":"];
    // Multiplayer: ticket:players:starting:map:mode:seq. Zombies adds the start location and the mode group before seq.
    const BOOL zm=_uncZombies;
    if(fields.count!=(zm?8:6) || ![_hostTicket isEqual:fields[0]] || !_hostName.length ||
       _uncBusy || [self uncRouteOpen]!=0 || _inLobby ||
       UIApplication.sharedApplication.applicationState!=UIApplicationStateActive)return;
    NSInteger count=fields[1].integerValue;
    NSString *map=fields[3],*mode=fields[4];
    NSString *location=zm?fields[5]:nil,*group=zm?fields[6]:nil;
    // The group follows the mode (the menu's dvar can still read 0 while the lobby builds); the lobby holds 4 players,
    // 8 in grief (UNCZombiesPolicy.h).
    if(zm)group=@(BO2UNCZombiesGroup(mode.UTF8String));
    const NSUInteger capacity=zm?BO2UNCZombiesCapacity(mode.UTF8String):18;
    BOOL starting=[fields[2] isEqual:@"1"];
    // A final UI sample during teardown must not replace the load deadline
    // with the short lobby timeout. A continuing lobby will send another.
    if(_publisher && _hostPlaying)return;
    if(_publisher && _hostStarting && !starting){
        _hostStarting=NO;
        fprintf(stderr,"[unc-host] holding launch across final menu sample\n");
        return;
    }
    if(!map.length || !mode.length || count<1 || (NSUInteger)count>capacity ||
       ![map hasPrefix:zm?@"zm_":@"mp_"] || [mode.lowercaseString isEqual:@"k9"] ||
       [mode.lowercaseString isEqual:@"party"] || !BO2UNCHasMapFiles(_gameFiles,map,zm?@"zm":@"mp")){
        fprintf(stderr,"[unc-host] unsupported party %s\n",message.UTF8String);
        if(_publisher)[self stopUNCListing];
        void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
        if (publish) publish(zm?"H\tstatus\tCHOOSE AN INSTALLED ZOMBIES MAP AND MODE\n":"H\tstatus\tCHOOSE AN INSTALLED MP MAP AND MODE\n");
        return;
    }
    if(!_publisher){
        ++_joinGeneration;
        [self clearStay];[self clearUNCNotice];
        _quickActive=NO;_quickRows=nil;_findPopular=NO;
        [_joinWatch cancel];[_menuRequest cancel];_menuRequest=nil;
        _publisher=[BO2UNCMatchPublisher new];
        if(zm)[_publisher startWithHandle:_game map:map mode:mode name:_hostName pin:_hostPIN zombies:YES capacity:capacity location:location group:group];
        else [_publisher startWithHandle:_game map:map mode:mode name:_hostName pin:_hostPIN];
        __weak ModePicker *weakSelf=self;
        _hostObserver=[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){[weakSelf stopUNCListing];}];
        fprintf(stderr,"[unc-host] waiting room %s\n",message.UTF8String);
    }
    _hostReturning=NO;
    _hostStarting=starting;
    // The listing ends this long after the lobby's last report (leaving the lobby stops the reports). BO2_UNC_HOST_IDLE_MS lengthens it for
    // the simulator test of a STEAM tap inside that window (a key press through lldb takes seconds).
    static int64_t idleMs=-1;
    if(idleMs<0){const char *e=getenv("BO2_UNC_HOST_IDLE_MS");idleMs=e&&atoll(e)>0?atoll(e):9000;}
    _hostDeadline=NowMs()+(starting?120000:idleMs);
    _hostPlaying=NO;
    if(zm)[_publisher updateLocation:location group:group capacity:capacity];
    [_publisher updateMap:map mode:mode players:count starting:starting active:NO];
    _hostMap=map;_hostMode=mode;_hostPlayers=count;
    NSString *status=_publisher.status.uppercaseString ?: @"CONNECTING";
    NSString *data=[NSString stringWithFormat:@"H\tstatus\t%@\n%@",status,_onlineRequested?@"A\tsteam\tonline\n":@""];
    void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
    if(publish)publish(data.UTF8String);
}
- (void)tickUNCParty {
    const uint32_t state=ClientState(_game,!_uncZombies);
    const uint32_t party=HostedParty(_game,_uncZombies);
    static uint32_t lastParty=UINT32_MAX;
    if(party!=lastParty){fprintf(stderr,"[unc-host] party host=%u member=%u active=%u state=%u\n",party&1,party>>1&1,party>>2&1,state);lastParty=party;}
    if(state==10){
        if(!_hostPlaying){
            [_publisher updateMap:_hostMap mode:_hostMode players:_hostPlayers starting:NO active:YES];
            _hostPlaying=YES;
        }
        NSString *event=[_publisher takeJoinNotice];
        if(event){
            [self showUNCNotice:event cancellable:NO];
            UIView *banner=[self.view viewWithTag:0xB02C];
            BO2UNCMatchPublisher *session=_publisher;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC),dispatch_get_main_queue(),^{
                if(self->_publisher==session && [self.view viewWithTag:0xB02C]==banner &&
                   [((UILabel *)banner).text isEqual:event])[self clearUNCNotice];
            });
        }
    }else if(_hostPlaying){
        // The game keeps the party and reloads its menus. Closing here cut every guest off from the lobby they share.
        // The new menu finds the ticket below and reports the roster again (receiveUNCParty:); without it, the deadline ends the listing.
        _hostPlaying=NO;_hostStarting=NO;
        _hostDeadline=NowMs()+60000;
        _hostReturning=YES;_hostPartyGone=0;
        [_publisher matchEnded];
        fprintf(stderr,"[unc-host] match ended, returning to the lobby\n");
        void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
        NSString *data=[NSString stringWithFormat:@"H\tstatus\t%@\nH\tresume\t%@\n%@",_publisher.status.uppercaseString ?: @"CONNECTING",
            _hostTicket,_onlineRequested?@"A\tsteam\tonline\n":@""];
        if(publish)publish(data.UTF8String);
    }else if(_hostReturning && (party&3)!=3 && ++_hostPartyGone>=4){
        // The host left or disbanded the party instead of going back to its lobby.
        fprintf(stderr,"[unc-host] no lobby to return to\n");
        [self endUNCMatch];
    }else if(NowMs()>_hostDeadline){
        fprintf(stderr,"[unc-host] closing host state=%u playing=%d\n",state,_hostPlaying);
        [self stopUNCListing];
    }
}
