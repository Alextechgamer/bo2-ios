// ---- UNC servers: pick one, switch to another, search by mode and stay with a server, all while the game runs ----
// The game process starts once per launch. A join is a sequence that can run again inside it: leave the current server
// (the game's own `disconnect`), wait for the client to be back at its menu, resolve a route, queue the connect, and watch
// the client's connection state to tell whether the join worked. Every step belongs to a generation number: a new join,
// a cancel or the end of the game raises it, and every continuation of an older one (resolve completion, PIN prompt,
// relay watcher, lobby poll, timers) checks it and does nothing, so a stale step can never act on a newer join.
- (void *)gameFunction:(const char *)name { return _game ? dlsym(_game,name) : NULL; }
- (BO2UNCPhase)uncPhase { return _game ? BO2UNCClientPhase(ClientState(_game,!_uncZombies)) : BO2UNCPhaseUnknown; }
// Whether the transport's route is open: -1 unknown (the runtime lacks bo2_unc_active), 0 closed, 1 open. The game's own
// disconnect closes it, so it tells a session's end without depending on what the client state values mean.
- (NSInteger)uncRouteOpen {
    bool (*active)(void)=[self gameFunction:"bo2_unc_active"];
    return active?(active()?1:0):-1;
}
// At the game's menu: the client state says so, or the route is closed and the client is not in a match.
- (BOOL)uncAtMenu {
    const BO2UNCPhase phase=[self uncPhase];
    return phase==BO2UNCPhaseMenu || ([self uncRouteOpen]==0 && phase!=BO2UNCPhaseActive);
}
- (BOOL)uncLobbiesEnabled { return [[NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2UNCLobbyJoiningEnabled"] boolValue]; }
- (BOOL)uncRunning { return _started && gRunning && !_gameEnded && _uncRun; }
// The reason a row cannot be joined at all, or nil: the gates a list tap, Find Match and a rejoin all share.
- (NSString *)uncRefusalForRow:(NSDictionary *)server files:(NSURL *)files {
    NSString *mode = [server[@"mode"] isEqual:@"zm"] ? @"zms" : @"mps";
    if (!UNCModeEnabled(mode)) return @"This game mode is unavailable in this build.";
    NSString *reason=BO2UNCJoinUnavailableReason(server);
    if(reason)return reason;
    if ([self uncRunning] && _uncZombies != [server[@"mode"] isEqual:@"zm"])
        return @"Choose a server for the running game mode.";
    if([server[@"state"] isEqual:@"lobby"] && ![self uncLobbiesEnabled])
        return @"This build cannot join a UNC lobby yet. Choose a server that is in a match.";
    if(![server[@"state"] isEqual:@"lobby"] && !BO2UNCHasMapFiles(files,server[@"mapname"],server[@"mode"]))return @"This map is not installed. Import its game files or choose another server.";
    return nil;
}
- (NSURL *)uncGameFiles:(NSString **)problem {
    if(_gameFiles)return _gameFiles;
    NSError *failure=nil;NSURL *assets=GameDirectory(nil, &failure);
    if(!assets&&problem)*problem=failure.localizedDescription?:@"The game files could not be opened.";
    return assets;
}
// What the player sees while a join runs, a floating line at the top with a Cancel button.
- (void)showUNCNotice:(NSString *)text cancellable:(BOOL)cancellable {
    UILabel *notice=(UILabel *)[self.view viewWithTag:0xB02C];
    if(![notice isKindOfClass:UILabel.class]) {
        notice=[UILabel new];notice.tag=0xB02C;
        notice.numberOfLines=0;notice.textAlignment=NSTextAlignmentCenter;
        notice.textColor=UIColor.whiteColor;
        notice.backgroundColor=[UIColor.blackColor colorWithAlphaComponent:0.75];
        notice.font=[UIFont preferredFontForTextStyle:UIFontTextStyleCallout];
        notice.translatesAutoresizingMaskIntoConstraints=NO;
        [self.view addSubview:notice];
        [NSLayoutConstraint activateConstraints:@[
            [notice.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
            [notice.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8],
            [notice.widthAnchor constraintLessThanOrEqualToAnchor:self.view.widthAnchor multiplier:0.7]
        ]];
    }
    notice.text=text;
    UIButton *cancel=(UIButton *)[self.view viewWithTag:0xB02D];
    if(cancellable && ![cancel isKindOfClass:UIButton.class]) {
        cancel=Chip(@"Cancel",@"xmark");cancel.tag=0xB02D;cancel.accessibilityIdentifier=@"unc-cancel";
        [cancel addTarget:self action:@selector(cancelUNC) forControlEvents:UIControlEventTouchUpInside];
        cancel.translatesAutoresizingMaskIntoConstraints=NO;
        [self.view addSubview:cancel];
        [NSLayoutConstraint activateConstraints:@[
            [cancel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
            [cancel.topAnchor constraintEqualToAnchor:notice.bottomAnchor constant:6],
            [cancel.heightAnchor constraintEqualToConstant:34]
        ]];
    } else if(!cancellable) [cancel removeFromSuperview];
}
- (void)clearUNCNotice {
    [[self.view viewWithTag:0xB02C] removeFromSuperview];
    [[self.view viewWithTag:0xB02D] removeFromSuperview];
}
- (NSString *)uncJoinNotice {
    NSString *name=_uncServerName.length?_uncServerName:@"the server";
    if(_rejoining)return [NSString stringWithFormat:@"Rejoining %@...",name];
    if(_quickActive)return BO2UNCQuickJoinSearching(_quickModeName,_quickTried);
    return [NSString stringWithFormat:@"Joining %@...",name];
}
// The small Servers control: shown only at the game's menu (not loading, not in a match), so it never covers play and
// cannot be hit by accident mid-match. Top right, clear of the touch controls.
- (void)installServersChip {
    UIButton *chip=Chip(@"Servers",@"list.bullet.rectangle");
    chip.tag=0xB02E;chip.accessibilityIdentifier=@"unc-servers-chip";chip.hidden=YES;
    chip.translatesAutoresizingMaskIntoConstraints=NO;
    [chip addTarget:self action:@selector(browseUNC) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:chip];
    [NSLayoutConstraint activateConstraints:@[
        [chip.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-12],
        [chip.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8],
        [chip.heightAnchor constraintEqualToConstant:34]
    ]];
    _serversChip=chip;
}
- (void)updateServersChip {
    _serversChip.hidden=![self uncRunning] || _uncBusy || ![self uncAtMenu] || self.presentedViewController!=nil;
}
- (void)browseUNC {
    if (!UNCEnabled() || _checking || _installer || _uncBusy) return;
    const BOOL running=[self uncRunning];
    if (_started && !running) return;
    // The state is read again here: the Servers control follows the game's state a moment late.
    if (running && ![self uncAtMenu]) return;
    // Opening the list is a player action: it ends any automatic rejoin and forgets the remembered PIN.
    [self clearStay];
    [self presentUNCList:nil];
}
- (void)presentUNCList:(NSString *)message {
    if (_guestMenu && message.length) { [self finishUNCAttempt:message]; return; }
    BO2UNCServerBrowser *browser=[[BO2UNCServerBrowser alloc] initWithStyle:UITableViewStyleInsetGrouped];
    browser.message=message;
    if (!UNCModeEnabled(@"mps")) browser.runningMode=@"zm";
    if (!UNCModeEnabled(@"zms")) browser.runningMode=@"mp";
    if([[NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2UNCJoiningEnabled"] boolValue]) {
        __weak typeof(self) weakSelf=self;
        browser.joinServer=^(NSDictionary *server,NSString *name,NSString *pin){[weakSelf joinUNCServer:server name:name pin:pin];};
        browser.findMatch=^(NSDictionary *mode,NSArray<NSDictionary *> *rows,NSString *name){[weakSelf quickJoinMode:mode rows:rows name:name];};
        if([self uncRunning]) {
            browser.lockedName=_uncPlayerName;
            browser.runningMode=_uncZombies ? @"zm" : @"mp";
        }
    }
    UIViewController *top=self;
    while(top.presentedViewController)top=top.presentedViewController;
    if([self uncRunning] && _uncZombies && !_onlineRequested && !_guestMenu) {   // a game with the UNC menu has STEAM in its own main menu
        [browser loadViewIfNeeded];
        __weak typeof(self) weakSelf=self;
        UIBarButtonItem *steam=[[UIBarButtonItem alloc] initWithPrimaryAction:[UIAction actionWithTitle:@"Steam" image:nil
            identifier:nil handler:^(UIAction *action){
                [weakSelf dismissViewControllerAnimated:YES completion:^{ [weakSelf connectSteam]; }];
            }]];
        browser.navigationItem.rightBarButtonItems=[browser.navigationItem.rightBarButtonItems ?: @[] arrayByAddingObject:steam];
    }
    [top presentViewController:[[UINavigationController alloc] initWithRootViewController:browser] animated:YES completion:nil];
}
- (void)prepareUNCJoinForRow:(NSDictionary *)server name:(NSString *)name pin:(NSString *)pin {
    _uncDirectoryMode=[server[@"mode"] copy];
    _uncServerID=server[@"id"];_uncServerName=server[@"hostname"];_uncPlayerName=name;
    _uncPin=BO2UNCPinValid(pin)?[pin copy]:nil;
    _uncLobby=[server[@"state"] isEqual:@"lobby"];
    _server=nil;
    if (!_started) _onlineRequested=NO;
}
// A server chosen in the list, before the game has started (the first join starts it) or while it runs (a switch).
- (void)joinUNCServer:(NSDictionary *)server name:(NSString *)name pin:(NSString *)pin {
    if(_checking || _uncBusy)return;
    const BOOL running=[self uncRunning];
    if(_started && !running)return;
    NSString *problem=nil;
    NSURL *files=[self uncGameFiles:&problem];
    NSString *refusal=files?[self uncRefusalForRow:server files:files]:problem;
    if(refusal){
        if(running)[self presentUNCList:refusal];else _status.text=refusal;
        return;
    }
    _quickActive=NO;_quickRows=nil;_rejoining=NO;
    [self prepareUNCJoinForRow:server name:name pin:pin];
    if(running)[self beginUNCSwitch];else [self startLocal:[_uncDirectoryMode isEqual:@"zm"] ? @"zms" : @"mps"];
}
// Find Match: the first suitable open server for the chosen mode, with at most BO2UNCQuickJoinAttempts() tries in all.
// It never hosts: with nothing suitable it says so.
- (void)quickJoinMode:(NSDictionary *)mode rows:(NSArray<NSDictionary *> *)rows name:(NSString *)name {
    if(_checking || _uncBusy)return;
    const BOOL running=[self uncRunning];
    if(_started && !running)return;
    NSString *problem=nil;
    NSURL *files=[self uncGameFiles:&problem];
    if(!files){if(running)[self presentUNCList:problem];else _status.text=problem;return;}
    NSArray<NSDictionary *> *order=BO2UNCQuickJoinOrder(rows,mode[@"key"],[self uncLobbiesEnabled],^NSString *(NSDictionary *row){
        return [self uncRefusalForRow:row files:files];
    });
    fprintf(stderr,"[unc-quick] %lu candidates for the chosen mode\n",(unsigned long)order.count);
    if(!order.count) {
        NSString *none=BO2UNCQuickJoinNoServers(mode[@"name"]);
        if(running)[self presentUNCList:none];else _status.text=none;
        return;
    }
    _quickRows=order;_quickTried=0;_quickModeName=[mode[@"name"] copy];_quickActive=YES;_rejoining=NO;
    _uncPlayerName=name;
    [self quickJoinTryNext:nil];
}
// Starts the next candidate, or ends the search. Returns after having handled the failure that called it.
- (void)quickJoinTryNext:(NSString *)previousFailure {
    if(!_quickActive)return;
    if(_quickTried>=BO2UNCQuickJoinAttempts() || _quickTried>=_quickRows.count) {
        NSString *ended=_quickTried==0?BO2UNCQuickJoinNoServers(_quickModeName):BO2UNCQuickJoinGaveUp(_quickModeName,_quickTried);
        if(previousFailure.length)ended=[ended stringByAppendingFormat:@" Last reason: %@",previousFailure];
        _quickActive=NO;_quickRows=nil;
        [self finishUNCAttempt:ended];
        return;
    }
    NSDictionary *row=_quickRows[_quickTried++];
    fprintf(stderr,"[unc-quick] try %lu of %lu\n",(unsigned long)_quickTried,(unsigned long)BO2UNCQuickJoinAttempts());
    [self prepareUNCJoinForRow:row name:_uncPlayerName pin:nil];
    if([self uncRunning])[self beginUNCSwitch];else [self startLocal:[_uncDirectoryMode isEqual:@"zm"] ? @"zms" : @"mps"];
}
// Leave whatever the game is doing (a match, a load, a stale join), reach the menu, then run the join chosen above.
- (void)beginUNCSwitch {
    const NSUInteger generation=++_joinGeneration;
    _uncBusy=YES;_deliberateLeave=NO;
    [_joinWatch cancel];[_matchWatch stop];[_uncSession cancel];_uncSession=nil;_joinPin=nil;
    [self showUNCNotice:[self uncJoinNotice] cancellable:YES];
    const BO2UNCPhase phase=[self uncPhase];
    // With neither a state word nor the route export nothing can be told: treat the game as at its menu (as before).
    const BOOL atMenu=[self uncAtMenu] || (phase==BO2UNCPhaseUnknown && [self uncRouteOpen]<0);
    if(atMenu) {
        // Already at the menu (a failed join, a dropped match, the first screen): a short pause, then the join. A lobby
        // the player is sitting in is at the menu too: it is left with the same disconnect (unverified on a device).
        if(_inLobby) {
            void (*leave)(const char *)=[self gameFunction:"bo2_cmd_queue"];
            if(leave){leave("disconnect");fprintf(stderr,"[unc-flow] leaving the lobby\n");}
            _inLobby=NO;
            [self settleThenJoin:generation after:4.0];
            return;
        }
        [self settleThenJoin:generation after:phase==BO2UNCPhaseUnknown?0:1.0];
        return;
    }
    void (*queue)(const char *)=[self gameFunction:"bo2_cmd_queue"];
    if(!queue){[self uncConnectionFailed:@"The game cannot be told to leave its current server."];return;}
    fprintf(stderr,"[unc-flow] leaving the current server (client state %u)\n",ClientState(_game,!_uncZombies));
    [self showUNCNotice:@"Leaving the current server..." cancellable:YES];
    _deliberateLeave=YES;[_matchWatch stop];
    uint32_t seq=0;bool (*last)(uint32_t *,uint32_t *,bool *,int32_t *)=[self gameFunction:"bo2_unc_last_disconnect"];
    if(last)last(&seq,NULL,NULL,NULL);
    _leaveSeq=seq;
    queue("disconnect");
    _leaveWatch=[BO2UNCLeaveWatch new];[_leaveWatch beginAt:NowMs()];
    [self pollLeave:generation];
}
- (void)pollLeave:(NSUInteger)generation {
    if(generation!=_joinGeneration || _gameEnded)return;
    switch([_leaveWatch tickPhase:[self uncPhase] at:NowMs() routeOpen:[self uncRouteOpen]]) {
    case 1: {   // back at the menu
        // Record the observed caller as a veto for subsequent automatic rejoins.
        uint32_t seq=0,caller=0;bool (*last)(uint32_t *,uint32_t *,bool *,int32_t *)=[self gameFunction:"bo2_unc_last_disconnect"];
        if(last && last(&seq,&caller,NULL,NULL) && seq!=_leaveSeq && caller)[self learnLeaveCaller:caller];
        _dropSeq=seq?seq:_dropSeq;
        _deliberateLeave=NO;
        void (*uncStop)(void)=[self gameFunction:"bo2_unc_stop"];
        if(uncStop)uncStop();   // every start, map and format call refuses while a route is still open
        fprintf(stderr,"[unc-flow] back at the menu, joining\n");
        // The frontend needs a few seconds after a disconnect before it takes a connect command.
        [self settleThenJoin:generation after:4.0];
        return;
    }
    case 2:
        [self uncConnectionFailed:@"The game did not get back to its menu. Wait for it to settle, then choose a server again."];
        return;
    default:
        break;
    }
    __weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{[weakSelf pollLeave:generation];});
}
- (void)learnLeaveCaller:(uint32_t)caller {
    if(!_leaveCallers)_leaveCallers=[NSMutableSet new];
    if([_leaveCallers containsObject:@(caller)])return;
    [_leaveCallers addObject:@(caller)];
    [NSUserDefaults.standardUserDefaults setObject:_leaveCallers.allObjects forKey:@"BO2UNCLeaveCallers"];
    fprintf(stderr,"[unc-flow] learned the caller address of the game's own leave\n");
}
- (void)settleThenJoin:(NSUInteger)generation after:(NSTimeInterval)seconds {
    __weak typeof(self) weakSelf=self;
    seconds=MAX(seconds,(_frontendReadyAt-NowMs())/1000.0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(seconds*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        typeof(self) self=weakSelf;
        if(!self || self->_gameEnded || generation!=self->_joinGeneration)return;
        [self runUNCJoin:generation];
    });
}
// Tears down what a join left running, without ending the game: the join's own work, then the connection (a disconnect
// when the client is not at its menu) and the transport's route.
- (void)teardownUNCConnection {
    const NSUInteger generation=_joinGeneration;
    _deliberateLeave=NO;
    [_joinWatch cancel];[_matchWatch stop];[_uncSession cancel];_uncSession=nil;_uncPin=nil;_joinPin=nil;_inLobby=NO;
    void (*queue)(const char *)=[self gameFunction:"bo2_cmd_queue"];
    if(queue && _game && ![self uncAtMenu]) {
        // The game's own disconnect ends the session and closes the route: its caller is recorded (that is how the
        // launcher learns which caller is the game's own leave) and the host gets the final packets. Closing the route
        // here as well would hide the disconnect from the transport, so the stop is only a fallback a few seconds later.
        queue("disconnect");
        __weak typeof(self) weakSelf=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            typeof(self) self=weakSelf;
            if(!self || self->_gameEnded || generation!=self->_joinGeneration || self->_uncBusy || self->_matchWatch.watching)return;
            void (*stop)(void)=[self gameFunction:"bo2_unc_stop"];
            if(stop)stop();
        });
        return;
    }
    void (*uncStop)(void)=[self gameFunction:"bo2_unc_stop"];
    if(uncStop)uncStop();
}
- (void)cancelUNC {
    fprintf(stderr,"[unc-session] cancelled by the player\n");
    ++_joinGeneration;
    _quickActive=NO;_quickRows=nil;_rejoining=NO;
    [self clearStay];
    [self teardownUNCConnection];
    [self finishUNCAttempt:@"The join was cancelled."];
}
// A join, search or rejoin is over without a match: the notice goes and the player is back at the server list with the reason.
- (void)finishUNCAttempt:(NSString *)message {
    _uncBusy=NO;_rejoining=NO;
    [self clearUNCNotice];
    if(_gameEnded)return;
    if(_guestMenu || self.presentedViewController){
        // A list or a prompt is already up: say it on the game instead, for a while.
        [self showUNCNotice:message cancellable:NO];
        const NSUInteger generation=_joinGeneration;__weak typeof(self) weakSelf=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(15*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            typeof(self) self=weakSelf;
            if(self && generation==self->_joinGeneration)[self clearUNCNotice];
        });
        return;
    }
    [self presentUNCList:message];
}
- (void)uncConnectionFailed:(NSString *)message {
    // The saved run log is the only record on a phone, so the reason goes there too.
    fprintf(stderr,"[unc-session] connection did not start: %s\n",message.UTF8String?:"");
    if(_gameEnded){[self clearUNCNotice];return;}
    ++_joinGeneration;
    [self teardownUNCConnection];
    _stayPin=nil;
    if(_quickActive){[self quickJoinTryNext:message];return;}
    [self finishUNCAttempt:[NSString stringWithFormat:@"UNC join failed: %@",message]];
}
// The match join worked: the client is in the match. From here a drop to the menu is watched (see matchDropped).
- (void)uncJoined {
    fprintf(stderr,"[unc-flow] joined\n");
    [self clearUNCNotice];
    if(!_rejoining)_automaticRejoins=0;
    _uncBusy=NO;_quickActive=NO;_quickRows=nil;_rejoining=NO;_deliberateLeave=NO;
    _stayID=_uncServerID;_stayName=_uncServerName;_stayPin=_joinPin;_inLobby=_uncLobby;
    if (_uncServerID.length) {
        NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
        NSMutableArray *recent=[[defaults stringArrayForKey:@"BO2UNCRecentServerIDs"] mutableCopy] ?: [NSMutableArray new];
        [recent removeObject:_uncServerID];
        [recent insertObject:_uncServerID atIndex:0];
        if (recent.count>20) [recent removeObjectsInRange:NSMakeRange(20,recent.count-20)];
        [defaults setObject:recent forKey:@"BO2UNCRecentServerIDs"];
    }
    if(!_uncLobby) {
        // Stay with this server when its match ends. The PIN, if one was used, is kept in memory for this stay only.
        _matchWatch=[BO2UNCMatchWatch new];[_matchWatch beginAt:NowMs()];
        _logMark=RunLogSize();
    }
    _joinPin=nil;
}
// ---- staying with the same server ----
// Forgets the stay: no automatic rejoin, and the remembered PIN is gone. Called when the player leaves, cancels, opens the
// list, is kicked or the game ends.
- (void)clearStay {
    [_rejoinPlan cancel];_rejoinPlan=nil;[_listRequest cancel];_listRequest=nil;
    BOOL notice=_stayNotice;_stayNotice=NO;
    _stayID=nil;_stayName=nil;_stayPin=nil;
    [_matchWatch stop];
    if(notice && !_uncBusy)[self clearUNCNotice];
}
- (void)matchDropped:(int64_t)activeMs {
    NSString *stayID=_stayID,*stayName=_stayName;
    if(!stayID.length)return;
    uint32_t seq=0,caller=0;bool heard=false;int32_t quiet=-1;
    bool (*last)(uint32_t *,uint32_t *,bool *,int32_t *)=[self gameFunction:"bo2_unc_last_disconnect"];
    BOOL fresh=last && last(&seq,&caller,&heard,&quiet) && seq!=_dropSeq;
    if(fresh)_dropSeq=seq;
    const BOOL deliberate=_deliberateLeave;
    // The game prints why it drops a session to its log; give that a moment to be written, then read the end of it.
    fflush(stderr);
    const unsigned long long size=RunLogSize(),mark=MAX(_logMark,size>131072?size-131072:0);
    NSString *dropLog=RunLogSince(mark);
    const NSUInteger generation=_joinGeneration;__weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.6*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        typeof(self) self=weakSelf;
        if(!self || self->_gameEnded || generation!=self->_joinGeneration || ![stayID isEqual:self->_stayID])return;
        NSString *reason=[(dropLog?:@"") stringByAppendingString:RunLogSince(size)?:@""];
        NSString *why=nil;
        NSMutableSet<NSNumber *> *serverDriven=[NSMutableSet new];
        for(id item in [NSUserDefaults.standardUserDefaults arrayForKey:@"BO2UNCServerDrivenCallers"]) {
            // Filled from a device log (the "session ended by a disconnect from 0x..." line): numbers or 0x... text.
            const unsigned long value=[item isKindOfClass:NSString.class]?strtoul([(NSString *)item UTF8String],NULL,0):[item unsignedLongValue];
            if(value)[serverDriven addObject:@(value)];
        }
        BOOL lobbyOnly=NO;
        const BOOL returnToLobby=!self->_uncZombies && [self uncLobbiesEnabled];
        const BOOL eligible=BO2UNCShouldRejoin(deliberate,YES,activeMs,reason,fresh?caller:0,self->_leaveCallers,serverDriven,fresh&&heard,fresh?quiet:-1,returnToLobby,&lobbyOnly,&why);
        // A full round starts a fresh retry allowance. Repeated immediate drops still stop after three attempts.
        if(returnToLobby && eligible && activeMs>=20000)self->_automaticRejoins=0;
        const BOOL again=eligible && reason.length && self->_automaticRejoins<3;
        fprintf(stderr,"[unc-flow] the match lasted %lld s and the session ended: %s, %s\n",activeMs/1000,why.UTF8String?:"",again?"rejoining":"not rejoining");
        if(!again){[self clearStay];return;}
        ++self->_automaticRejoins;
        self->_rejoinLobbyOnly=lobbyOnly;
        self->_rejoinPlan=[[BO2UNCRejoinPlan alloc] initAt:NowMs() lobbyOnly:lobbyOnly];
        self->_stayNotice=YES;
        [self showUNCNotice:[NSString stringWithFormat:lobbyOnly?@"Waiting for %@ to return to its lobby...":@"Rejoining %@... waiting for its next match.",stayName] cancellable:YES];
    });
}
// The same server is looked for in the public list (HTTPS): joins are never used to poll, each would count as a PIN attempt.
- (void)pollRejoinList {
    if(_listRequest)return;
    BO2UNCRejoinPlan *plan=_rejoinPlan;const NSUInteger generation=_joinGeneration;
    _listRequest=[BO2UNCDirectoryRequest new];
    __weak typeof(self) weakSelf=self;
    [_listRequest start:^(NSArray<NSDictionary *> *rows,NSError *error){
        typeof(self) self=weakSelf;
        if(!self)return;
        self->_listRequest=nil;
        if(plan!=self->_rejoinPlan || generation!=self->_joinGeneration || plan.over || self->_gameEnded)return;
        const int64_t now=NowMs();
        NSDictionary *found=nil;NSInteger step;
        if(error)step=[plan stepForFailedListAt:now];
        else {
            for(NSDictionary *row in rows)if([row[@"id"] isEqual:self->_stayID]){found=row;break;}
            NSString *hard=nil;
            if(found){
                NSString *files=nil;NSURL *url=[self uncGameFiles:&files];
                if([found[@"state"] isEqual:@"lobby"] && ![self uncLobbiesEnabled])
                    hard=BO2UNCJoinUnavailableReason(found);
                else hard=url?[self uncRefusalForRow:found files:url]:files;
                if([hard hasPrefix:@"This server is full"])hard=nil;   // a full server is waited for, not given up on
            }
            step=[plan stepForRow:found lobbiesAllowed:[self uncLobbiesEnabled] hardRefusal:hard at:now];
        }
        if(step==1) {
            // The one attempt: the stay's name and PIN go to a normal join.
            NSString *pin=self->_stayPin;
            self->_stayNotice=NO;self->_rejoinPlan=nil;
            self->_quickActive=NO;self->_quickRows=nil;self->_rejoining=YES;
            [self prepareUNCJoinForRow:found name:self->_uncPlayerName pin:pin];
            self->_stayPin=nil;self->_stayID=nil;
            [self beginUNCSwitch];
        } else if(step==2) {
            NSString *name=self->_stayName?:@"the server",*why=plan.reason;
            [self clearStay];
            [self finishUNCAttempt:[NSString stringWithFormat:@"Could not rejoin %@. %@",name,why]];
        }
    }];
}
// Every half second while the game runs a UNC session: the client's state, the join's outcome, a match that dropped, the
// rejoin wait, and whether the Servers control shows.
- (void)refreshGuestDirectory {
    if (_menuRequest || _hostFormTicket) return;   // a directory answer would replace the host popup's form line
    BO2UNCDirectoryRequest *request=[BO2UNCDirectoryRequest new];
    _menuRequest=request;
    [request start:^(NSArray<NSDictionary *> *rows,NSError *error){
        if (self->_menuRequest!=request) return;
        self->_menuRequest=nil;
        if (![self uncRunning] || self->_hostFormTicket) return;
        if (!error) self->_menuRows=rows;
        NSMutableString *snapshot=[NSMutableString stringWithFormat:@"I\tstatus\t%@\n",error?@"Refresh failed - retry":@"Refresh server list"];
        if (self->_steamLaunch && self->_onlineRequested) [snapshot appendString:@"A\tsteam\tonline\n"];
        NSCharacterSet *validKeys=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_:-"].invertedSet;
        void (^append)(NSString *,NSString *,NSString *)=^(NSString *kind, NSString *key, NSString *label) {
            if (!key.length || key.length>50 || [key rangeOfCharacterFromSet:validKeys].location!=NSNotFound) return;
            NSString *line=[NSString stringWithFormat:@"%@\t%@\t%@\n",kind,key,[label stringByReplacingOccurrencesOfString:@"^" withString:@""]];
            if ([snapshot lengthOfBytesUsingEncoding:NSUTF8StringEncoding]+[line lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<65536) [snapshot appendString:line];
        };
        for (NSDictionary *mode in BO2UNCFindModes(self->_menuRows))
            if ([mode[@"key"] isEqual:@"zombies"] == self->_uncZombies) append(@"P",mode[@"key"],mode[@"name"]);
        NSArray *recent=[NSUserDefaults.standardUserDefaults stringArrayForKey:@"BO2UNCRecentServerIDs"];
        NSString *rowMode=self->_uncZombies?@"zm":@"mp";   // the menu lists the running game's own servers
        for (NSDictionary *r in self->_menuRows) if ([r[@"mode"] isEqual:rowMode]) {
            NSUInteger index=recent ? [recent indexOfObject:r[@"id"]] : NSNotFound;
            append(@"S",r[@"id"],[NSString stringWithFormat:@"%@\t%@\t%@\t%@\t%@\t%d\t%d\t%lu\t%@",r[@"state"],r[@"gametype"],r[@"players"],r[@"max"],r[@"mapname"],BO2UNCServerNeedsPIN(r),[r[@"modded"] boolValue],(unsigned long)(index==NSNotFound?0:index+1),r[@"hostname"]]);
        }
        void (*publish)(const char*)=[self gameFunction:"bo2_unc_menu_data"];
        if (publish) publish(snapshot.UTF8String);
        if (self->_findPopular) {
            self->_findPopular=NO;
            if (self->_findGeneration!=self->_joinGeneration || self->_uncBusy || ![self uncAtMenu]) return;
            if (error) [self finishUNCAttempt:@"Could not refresh the server list. Try Find Match again."];
            else [self quickJoinMode:self->_uncZombies?@{@"key":@"zombies",@"name":@"Zombies"}:@{@"key":@"popular",@"name":@"Multiplayer"} rows:rows name:self->_uncPlayerName];
        }
    }];
}
// STEAM in the running game: the session is prepared here, then the game itself signs out of its offline network and signs
// in to the real one (SteamSwitch.inc). A build or an account that cannot do that closes the game instead (closeForSteam:).
- (void)connectSteam {
    // Every refusal says why, in the run log and, when there is something the player can do, on screen.
    if (_gameEnded || _closeForSteam) { fprintf(stderr,"[steam-tap] not started: the game is closing\n"); return; }
    if (_steamSwitching) {
        fprintf(stderr,"[steam-tap] not started: already connecting\n");
        if (!self.presentedViewController && _steamWait) [self presentViewController:_steamWait animated:YES completion:nil];
        return;
    }
    if (_onlineRequested) {
        fprintf(stderr,"[steam-tap] not started: already on Steam\n");
        [self steamNotice:@"Already connected to Steam."];
        return;
    }
    if (_publisher) {
        // STEAM is a main menu row, so the player has normally left the lobby already, but the listing outlives it until its own deadline
        // (9 s after the last lobby report, 60 s after a match). A tap in that window was refused and looked dead (0.8.20, Alex).
        const uint32_t state=ClientState(_game,!_uncZombies),party=HostedParty(_game,_uncZombies);
        const BOOL stillHosting=state==10 || _hostPlaying || (party&3)==3;
        fprintf(stderr,"[steam-tap] a host listing is up: state=%u party=%u playing=%d returning=%d -> %s\n",state,party,_hostPlaying,_hostReturning,
                stillHosting?"still hosting, not started":"the lobby was left, withdrawing the listing now");
        if (stillHosting) { [self steamNotice:@"You are hosting a lobby. Leave it first, then choose STEAM again."]; return; }
        [self endUNCMatch];   // sends bye to the directory before the network switch
    }
    if (_uncBusy) { fprintf(stderr,"[steam-tap] not started: a join is running\n"); [self steamNotice:@"A join is running. Cancel it, then choose STEAM again."]; return; }
    if (self.presentedViewController) { fprintf(stderr,"[steam-tap] not started: another screen is open\n"); return; }
    if (![BO2SteamSignIn accountName].length) {
        fprintf(stderr,"[steam-tap] sign in first\n");
        if (_guestMenu) [self finishUNCAttempt:@"Sign in, then choose STEAM again."];
        [BO2SteamSignIn presentFromViewController:self];
        return;
    }
    if ([self gameFunction:"bo2_steam_switch_request"] && [self uncAtMenu]) [self switchToSteam];
    else { fprintf(stderr,"[steam-tap] the game cannot switch now, asking to close it\n"); [self askCloseForSteam:nil]; }
}
// A short line over the game (the UNC notice), for a tap that cannot start anything.
- (void)steamNotice:(NSString *)text {
    [self showUNCNotice:text cancellable:NO];
    const NSUInteger generation=_joinGeneration;__weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        typeof(self) self=weakSelf;
        if(self && generation==self->_joinGeneration && !self->_uncBusy)[self clearUNCNotice];
    });
}
- (void)switchToSteam {
    NSString *mode=_uncZombies?@"zms":@"mps";
    NSURL *assets=_uncAssets;
    if (!assets) {
        fprintf(stderr,"[steam-tap] not started: the game files were not found\n");
        [self steamNotice:@"The game files were not found."];
        return;
    }
    _steamSwitching=YES;
    const NSUInteger run=++_steamSwitchRun;
    fprintf(stderr,"[steam-start] connecting inside the running game\n");
    // Shown at once, before anything is prepared; the message follows the stages (see requestSteamSwitch).
    UIAlertController *wait=[UIAlertController alertControllerWithTitle:@"Connecting to Steam"
        message:@"Preparing your Steam session..." preferredStyle:UIAlertControllerStyleAlert];
    [wait addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel
        handler:^(UIAlertAction *action){ if (run==self->_steamSwitchRun) [self endSteamSwitch:nil restart:NO]; }]];
    _steamWait=wait;
    [self presentViewController:wait animated:YES completion:nil];
    if (_steamLaunch) { [self requestSteamSwitch:run]; return; }   // started with a session, on the offline network
    NSURL *receiptURL=[NSBundle.mainBundle URLForResource:@"SteamOwnership" withExtension:@"plist"];
    NSDictionary *receipt=receiptURL?[NSDictionary dictionaryWithContentsOfURL:receiptURL]:nil;
    [BO2SteamRuntime prepareMode:mode assets:assets legacySteamID:[receipt[@"account"] unsignedLongLongValue]
        completion:^(BO2SteamLaunch *launch,NSError *failure){
            if (run!=self->_steamSwitchRun || self->_gameEnded) { [launch finish]; return; }
            if (!launch) { [self endSteamSwitch:failure.localizedDescription?:@"Steam did not answer." restart:NO]; return; }
            // The running game already uses the receipt's account. Another one needs a fresh start.
            if (!self->_uncGameAccount || launch.accountID != self->_uncGameAccount) {
                [launch finish];
                [self endSteamSwitch:@"This Steam account is not the one the game was started with." restart:YES];
                return;
            }
            self->_steamLaunch=launch;
            if (![launch installInHandle:self->_game]) { [self endSteamSwitch:@"The Steam session could not be used." restart:YES]; return; }
            [self requestSteamSwitch:run];
        }];
}
- (void)requestSteamSwitch:(NSUInteger)run {
    bool (*enable)(void)=[self gameFunction:"bo2_dw_enable_account_transport"];
    bool (*request)(int)=[self gameFunction:"bo2_steam_switch_request"];
    int (*result)(void)=[self gameFunction:"bo2_steam_switch_result"];
    uint32_t (*state)(void)=[self gameFunction:"bo2_live_state"];
    if (!enable || !request || !result || !state || ![self uncAtMenu] || !enable() || !request(1)) {
        [self endSteamSwitch:@"The running game could not switch to Steam." restart:YES];
        return;
    }
    NSDate *started=NSDate.date;
    __weak typeof(self) weakSelf=self;
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer){
        typeof(self) self=weakSelf;
        if (!self || self->_gameEnded || run!=self->_steamSwitchRun) { [timer invalidate]; return; }
        const int done=result();
        const uint32_t live=done==1?state():0;
        self->_steamWait.message=done==1
            ?[NSString stringWithFormat:@"Signing in to the game's servers... %.0f s\nThis can take up to a minute.",-started.timeIntervalSinceNow]
            :@"Switching the game to Steam...";
        if (done==1 && (live&0xff)==10 && (live&0x100)) {   // connected, and the account's own stats have arrived
            [timer invalidate];
            [self finishSteamSwitch:started];
        } else if (done<0) {
            [timer invalidate];
            [self endSteamSwitch:@"The running game could not switch to Steam." restart:YES];
        } else if (-started.timeIntervalSinceNow>100) {
            [timer invalidate];
            [self endSteamSwitch:@"The game's servers did not answer in time." restart:NO];
        }
    }];
}
- (void)finishSteamSwitch:(NSDate *)started {
    ++_steamSwitchRun;
    _steamSwitching=NO;
    _steamWait=nil;
    _onlineRequested=YES;
    fprintf(stderr,"[steam-start] connected inside the running game after %.0f s\n",-started.timeIntervalSinceNow);
    void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
    if (_guestMenu && publish) publish("I\tstatus\tREFRESH\nA\tsteam\tonline\n");   // the menu opens the Steam lobby
    const BOOL zombies=_uncZombies;
    const BOOL tell=zombies && !_guestMenu;   // the menu opens the Steam lobby itself
    [self dismissViewControllerAnimated:YES completion:^{ if (tell) [self finishUNCAttempt:@"Connected to Steam."]; }];
    if (_guestMenu) [self refreshGuestDirectory];
}

- (void)returnToUNC {
    if (!_onlineRequested || _steamSwitching || _uncBusy || _publisher || ![self uncAtMenu]) return;
    bool (*request)(int)=[self gameFunction:"bo2_steam_switch_request"];
    int (*result)(void)=[self gameFunction:"bo2_steam_switch_result"];
    bool (*native)(void)=[self gameFunction:"bo2_dw_route_native"];
    bool (*cancel)(void)=[self gameFunction:"bo2_steam_switch_cancel"];
    if (!request || !result || !native || !native() || !request(2)) {
        [self steamNotice:@"Leave the Steam lobby and try again from the main menu."];
        return;
    }
    _steamSwitching=YES;
    const NSUInteger run=++_steamSwitchRun;
    const int64_t deadline=NowMs()+15000;
    [self steamNotice:@"Leaving Steam and returning to UNC…"];
    __weak typeof(self) weakSelf=self;
    [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer){
        typeof(self) self=weakSelf;
        if (!self || self->_gameEnded || run!=self->_steamSwitchRun) { [timer invalidate]; return; }
        const int state=result();
        if (state==0 && NowMs()<deadline) return;
        if (state==0 && cancel && !cancel()) return;
        [timer invalidate];
        self->_steamSwitching=NO;
        if (state==1 && !native()) {
            self->_onlineRequested=NO;
            [self finishSteamLaunch];
            void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
            if (publish) publish("I\tstatus\tREFRESH\n");
            [self refreshGuestDirectory];
            [self steamNotice:@"UNC is ready."];
        } else {
            [self steamNotice:@"The game could not return to UNC. Try again from the main menu."];
        }
    }];
}
// Back to offline play after a connection that did not work out or was cancelled. UNC and local matches keep working.
- (void)endSteamSwitch:(NSString *)problem restart:(BOOL)restart {
    if (!_steamSwitching) return;
    const NSUInteger run=++_steamSwitchRun;
    fprintf(stderr,"[steam-start] not connected: %s\n",problem?problem.UTF8String:"cancelled");
    bool (*cancel)(void)=[self gameFunction:"bo2_steam_switch_cancel"];
    bool (*request)(int)=[self gameFunction:"bo2_steam_switch_request"];
    bool (*native)(void)=[self gameFunction:"bo2_dw_route_native"];
    bool (*pending)(void)=[self gameFunction:"bo2_steam_switch_pending"];
    if (cancel) cancel();
    const int64_t deadline=NowMs()+60000;
    __block BOOL asked=NO;
    __weak typeof(self) weakSelf=self;
    [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer){
        typeof(self) self=weakSelf;
        if (!self || self->_gameEnded || run!=self->_steamSwitchRun) { [timer invalidate]; return; }
        const BOOL online=native && native();
        const BOOL switching=pending && pending();
        if (online && !switching && !asked && request) {
            asked=request(2);
            if (asked) return;
        }
        const BOOL settled=!online && !switching;
        if (!settled && NowMs()<deadline) return;
        [timer invalidate];
        self->_steamSwitching=NO;
        self->_steamWait=nil;
        if (settled) [self finishSteamLaunch];
        // Keep the live context while the runtime still owns the Steam route.
        self->_onlineRequested=online;
        void (^tell)(void)=^{
            if (!settled) [self steamNotice:@"The switch did not finish. Return to the main menu before retrying."];
            else if (problem && restart) [self askCloseForSteam:problem];
            else if (problem) [self steamNotice:problem];
        };
        if ([self.presentedViewController isKindOfClass:UIAlertController.class])
            [self dismissViewControllerAnimated:YES completion:tell];
        else tell();
    }];
}
// The other way in: STEAM remembers the mode and closes the game; the next opening connects before the game starts and
// goes straight into that mode (viewDidAppear:).
- (void)askCloseForSteam:(NSString *)reason {
    NSString *mode=_uncZombies?@"zms":@"mps";
    UIAlertController *ask=[UIAlertController alertControllerWithTitle:@"Connect to Steam?"
        message:[NSString stringWithFormat:@"%@The game has to close first. Open it again and it will connect to Steam and go straight to %@.",
                 reason?[reason stringByAppendingString:@" "]:@"",Modes()[mode]]
        preferredStyle:UIAlertControllerStyleAlert];
    [ask addAction:[UIAlertAction actionWithTitle:@"Not Now" style:UIAlertActionStyleCancel handler:nil]];
    [ask addAction:[UIAlertAction actionWithTitle:@"Close Game" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action){ [self closeForSteam:mode]; }]];
    [self presentViewController:ask animated:YES completion:nil];
}
- (void)closeForSteam:(NSString *)mode {
    if (_closeForSteam || _gameEnded) return;
    _closeForSteam=YES;
    [NSUserDefaults.standardUserDefaults setObject:@{@"mode":mode,@"at":NSDate.date} forKey:@"BO2SteamNextStart"];
    [NSUserDefaults.standardUserDefaults synchronize];
    fprintf(stderr,"[steam-start] closing %s to reconnect with Steam\n",mode.UTF8String);
    EndRunLog();   // a chosen close, not a crash: the game's quit ends the process itself
    // The game's own quit saves its settings. Close anyway if it has not returned in time.
    void (*queue)(const char *)=[self gameFunction:"bo2_cmd_queue"];
    if (queue) queue("quit");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)((queue?6:0)*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        fprintf(stderr,"[steam-start] closed without waiting for the game\n");
        BO2RL_End(@"restart-for-steam");
        fflush(stderr);
        _exit(0);
    });
}
- (void)handleGuestMenu {
    bool (*take)(char *,size_t)=[self gameFunction:"bo2_unc_menu_action"];
    char buffer[128];
    if (!take || !take(buffer,sizeof(buffer))) return;
    NSString *command=[NSString stringWithUTF8String:buffer];
    {   // LOGS-099: which in-game menu row was chosen. The text after hf:, host: and setup: carries names and PINs: left out.
        NSString *shown=command;
        for(NSString *secret in @[@"bo2_unc_find hf:",@"bo2_unc_find host:",@"bo2_unc_find setup:"])
            if([command hasPrefix:secret])shown=[secret stringByAppendingString:@"<omitted>"];
        BO2RL_Event(@"menu-action",@"%@ busy=%d at_menu=%d popup=%d",shown,_uncBusy,[self uncAtMenu],self.presentedViewController!=nil);
    }
    // STEAM is always answered: take() has already removed the tap, so a quiet return here would look like a dead button.
    if ([command isEqual:@"bo2_unc_steam"]) {
        fprintf(stderr,"[steam-tap] received: busy=%d atMenu=%d presented=%d switching=%d online=%d\n",
                _uncBusy,[self uncAtMenu],self.presentedViewController!=nil,_steamSwitching,_onlineRequested);
        [self connectSteam];
        return;
    }
    if ([command isEqual:@"bo2_unc_find unc"]) {
        [self returnToUNC];
        return;
    }
    if (_steamSwitching || _onlineRequested) return;
    if (_uncBusy || ![self uncAtMenu] || self.presentedViewController) {
        // The first word only: the rest can carry a server id.
        NSString *verb=[[command componentsSeparatedByString:@" "] firstObject];
        if (![verb isEqual:@"bo2_unc_refresh"])
        fprintf(stderr,"[unc-menu] ignored %s: busy=%d atMenu=%d presented=%d\n",verb.UTF8String,_uncBusy,[self uncAtMenu],self.presentedViewController!=nil);
        return;
    }
    NSString *setupPrefix=@"bo2_unc_find setup:";
    if ([command hasPrefix:setupPrefix]) {
        [self beginUNCHostSetup:[command substringFromIndex:setupPrefix.length]];
        return;
    }
    NSString *formPrefix=@"bo2_unc_find hf:";
    if ([command hasPrefix:formPrefix]) {
        [self handleUNCHostForm:[command substringFromIndex:formPrefix.length]];
        return;
    }
    NSString *createPrefix=@"bo2_unc_find host:";
    if ([command hasPrefix:createPrefix]) {
        [self receiveUNCParty:[command substringFromIndex:createPrefix.length]];
        return;
    }
    if(_publisher)return;
    if ([command isEqual:@"bo2_unc_refresh"]) { [self refreshGuestDirectory]; return; }
    if ([command isEqual:@"bo2_unc_find popular"]) {
        _findPopular=YES;
        _findGeneration=_joinGeneration;
        [self refreshGuestDirectory];
        return;
    }
    for (NSDictionary *r in _menuRows) {
        if (![command isEqual:[@"bo2_unc_join " stringByAppendingString:r[@"id"]]]) continue;
        if (BO2UNCServerNeedsPIN(r)) [self askUNCPin:r[@"hostname"] submit:^(NSString *pin){[self joinUNCServer:r name:self->_uncPlayerName pin:pin];} cancel:^{}];
        else [self joinUNCServer:r name:_uncPlayerName pin:nil];
        return;
    }
    for (NSDictionary *mode in BO2UNCFindModes(_menuRows))
        if ([command isEqual:[@"bo2_unc_find " stringByAppendingString:mode[@"key"]]]) { [self quickJoinMode:mode rows:_menuRows name:_uncPlayerName]; return; }
    [self finishUNCAttempt:@"This entry has changed. Refresh the server list."];
}
- (void)uncTick {
    if(![self uncRunning]){return;}
    if (_guestMenu) [self handleGuestMenu];
    if(_publisher){[self tickUNCParty];return;}
    bool (*takeBrowserRequest)(void)=[self gameFunction:"bo2_unc_take_browser_request"];
    if(takeBrowserRequest && takeBrowserRequest() && !self.presentedViewController)[self browseUNC];
    const uint32_t previousState=_lastState;
    const uint32_t state=ClientState(_game,!_uncZombies);
    if(state!=_lastState){fprintf(stderr,"[unc-flow] client state %u -> %u\n",_lastState,state);_lastState=state;}
    const BO2UNCPhase phase=BO2UNCClientPhase(state);
    const NSInteger route=[self uncRouteOpen];
    if(route!=_lastRoute){fprintf(stderr,"[unc-flow] route %s\n",route<0?"unknown":route?"open":"closed");_lastRoute=route;}
    const int64_t now=NowMs();
    if(_inLobby && phase==BO2UNCPhaseActive && route==1 && _stayID.length) {
        _inLobby=NO;
        _matchWatch=[BO2UNCMatchWatch new];[_matchWatch beginAt:now];
        _logMark=RunLogSize();
    }
    if(_joinWatch.active) {
        if (phase==BO2UNCPhaseMenu && BO2UNCClientPhase(previousState)==BO2UNCPhaseConnecting) {
            const unsigned long long end=RunLogSize();
            const unsigned long long from=MAX(_joinLogStart,end>131072?end-131072:0);
            if ([RunLogSince(from) containsString:@"Com_ERROR: EXE_SERVERISFULL"]) {
                [_joinWatch cancel];
                [self uncConnectionFailed:@"The server filled up before the match started."];
                return;
            }
        }
        const NSInteger outcome=[_joinWatch tickPhase:phase at:now routeOpen:route];
        if(outcome==1)[self uncJoined];
        else if(outcome==2)[self uncConnectionFailed:_joinWatch.reason];
    } else if(_matchWatch.watching) {
        const int64_t lasted=[_matchWatch tickPhase:phase at:now routeOpen:route];
        if(lasted>=0)[self matchDropped:lasted];
    }
    if(_rejoinPlan && !_rejoinPlan.over && [_rejoinPlan dueAt:now])[self pollRejoinList];
    [self updateServersChip];
}
// Asks for a private UNC server's PIN over the running game. The PIN goes only to submit: it is not stored, logged or
// shown in the alert text, and the field is cleared when read. Malformed input asks again without sending anything.
- (void)askUNCPin:(NSString *)message submit:(void (^)(NSString *pin))submit cancel:(void (^)(void))cancel {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Private UNC Server" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field){
        field.placeholder=@"4-digit PIN";field.secureTextEntry=YES;field.keyboardType=UIKeyboardTypeNumberPad;
        field.autocorrectionType=UITextAutocorrectionTypeNo;field.autocapitalizationType=UITextAutocapitalizationTypeNone;
        field.spellCheckingType=UITextSpellCheckingTypeNo;field.accessibilityIdentifier=@"unc-pin";
    }];
    __weak UIAlertController *weakAlert=alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action){cancel();}]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Join" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        UITextField *field=weakAlert.textFields.firstObject;
        NSString *pin=[field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];field.text=nil;
        if(!BO2UNCPinValid(pin)){[self askUNCPin:@"A PIN is exactly 4 digits. Enter it again." submit:submit cancel:cancel];return;}
        submit(pin);
    }]];
    UIViewController *top=self;
    while(top.presentedViewController)top=top.presentedViewController;
    [top presentViewController:alert animated:YES completion:nil];
}
// A lobby join has no single moment of success: the notice goes when the host accepts, and the join can still end later
// (failed, timed out, host lost, left). Poll its outcome (the transport keeps the deadlines) and say why when it did not work.
- (void)watchUNCLobby:(int (*)(char *,size_t))poll generation:(NSUInteger)generation {
    if(_gameEnded || generation!=_joinGeneration)return;
    char reason[200]="";
    int state=poll(reason,sizeof reason);
    // The frontend pumps console commands even when it is not polling game packets.
    if(state!=2){
        void (*queue)(const char*)=[self gameFunction:"bo2_cmd_queue"];
        if(queue)queue("bo2_unc_party_tick");
    }
    if(state==3){[self uncConnectionFailed:[NSString stringWithFormat:@"The lobby join ended: %s",reason]];return;}
    if(state==0 || state==4){
        // Left or cancelled: nothing more to report (a leave started by the player already cleaned up).
        if(_uncBusy){_uncBusy=NO;_quickActive=NO;[self clearUNCNotice];}
        return;
    }
    // Accepted: the notice goes, but keep watching, so a host that is lost later is reported too.
    if(state==2){if(_uncBusy)[self uncJoined];}
    else [self showUNCNotice:@"Joining UNC lobby..." cancellable:YES];
    __weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{[weakSelf watchUNCLobby:poll generation:generation];});
}
// A direct match route can be dead on arrival: a player on the host's own network is given the host's public address,
// which a router without NAT loopback never delivers. The transport counts the game's unanswered probes; once the direct
// way has failed it hands out the single relay fallback (a duplicate of the route's socket, held for this request).
// The relay is asked for on that socket, with the PIN again for a private server, every gate of the first resolve
// applies again (inside the session), and the transport is then redirected: the game keeps talking to the host's
// address and is not reconnected. Whatever happens, there is no second fallback. The PIN is kept only until the
// request leaves, and is never logged. Every step belongs to its join's generation.
- (void)watchUNCRelayRoute:(int (*)(void))begin ready:(bool (*)(const char *,uint16_t))ready failed:(void (*)(void))failed
                       lobby:(BOOL)lobby map:(NSString *)map checksum:(NSString *)checksum generation:(NSUInteger)generation {
    if(_gameEnded || generation!=_joinGeneration)return;
    int descriptor=begin();
    if(descriptor==-2){_uncPin=nil;return;}   // the host answered directly, the fallback was taken, or the join ended
    if(descriptor<0) {
        __weak typeof(self) weakSelf=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            [weakSelf watchUNCRelayRoute:begin ready:ready failed:failed lobby:lobby map:map checksum:checksum generation:generation];
        });
        return;
    }
    NSString *pin=_uncPin;_uncPin=nil;
    fprintf(stderr,"[unc-session] direct route got no reply, trying relay\n");
    if(_uncBusy)[self showUNCNotice:@"The direct route did not answer; trying the relay..." cancellable:YES];
    _uncSession=[BO2UNCSession new];
    [_uncSession resolveServer:_uncServerID mode:_uncDirectoryMode pin:pin relay:YES reuseSocket:descriptor
        completion:^(BO2UNCRoute *route,NSError *failure){
        if(self->_gameEnded || generation!=self->_joinGeneration)return;
        self->_uncSession=nil;
        NSString *problem=nil;
        if(!route)problem=failure.localizedDescription?:@"No relay route was found.";
        else if(!route.relay || route.lobby!=lobby)problem=@"The UNC relay answer was not usable.";
        // The game was started for one map and one wire format; a relay answer for another is not this join.
        else if((!lobby && ![route.serverInfo[@"mapname"] isEqual:map]) || ![route.serverInfo[@"netfieldchk"] isEqual:checksum])
            problem=@"The server changed while the relay was being requested. Refresh the list and retry.";
        if(problem){
            if(failure.code==BO2UNCErrorRateLimited){self->_quickActive=NO;self->_quickRows=nil;}
            failed();   // the direct route carries on alone; nothing is tried again
            fprintf(stderr,"[unc-session] relay fallback did not work\n");
            [self uncConnectionFailed:[NSString stringWithFormat:@"The direct route did not answer, and the relay could not be used. %@",problem]];
            return;
        }
        if(!ready(route.host.UTF8String,route.port)){
            fprintf(stderr,"[unc-session] relay fallback did not work: the join had ended\n");return;
        }
        fprintf(stderr,"[unc-session] relay route installed; waiting for the host\n");
        if(self->_uncBusy)[self showUNCNotice:[self uncJoinNotice] cancellable:YES];
    }];
}
// The join sequence, the same for the first join of a launch and for every later one: resolve a route to the chosen
// server (asking for its PIN when it refuses one), then hand it to the game's transport and queue the connect. Called
// once the game is at its menu. The generation says which join this is; nothing here acts for an older one.
- (void)runUNCJoin:(NSUInteger)generation {
    void *handle=_game;NSURL *game=_gameFiles;
    bool (*uncStart)(int,const char*,uint16_t)=dlsym(handle,"bo2_unc_start");
    bool (*compat)(uint32_t)=dlsym(handle,"bo2_unc_set_netfield_checksum");
    bool (*map)(const char*,const char*)=dlsym(handle,_uncZombies ? "bo2_unc_set_zombies_map" : "bo2_unc_set_map");
    bool (*joinLobby)(int,const char*,uint16_t)=dlsym(handle,"bo2_unc_join_lobby");
    int (*lobbyPoll)(char*,size_t)=dlsym(handle,"bo2_unc_lobby_poll");
    // The relay fallback exports are optional: a runtime without them joins directly only, as before.
    bool (*watchDirect)(bool)=dlsym(handle,"bo2_unc_watch_direct");
    int (*relayBegin)(void)=dlsym(handle,"bo2_unc_relay_begin");
    bool (*relayReady)(const char*,uint16_t)=dlsym(handle,"bo2_unc_relay_ready");
    void (*relayFailed)(void)=dlsym(handle,"bo2_unc_relay_failed");
    void (*uncStop)(void)=dlsym(handle,"bo2_unc_stop");
    void (*queue)(const char*)=dlsym(handle,"bo2_cmd_queue");
    if(!uncStart || !compat || !map || !queue){[self uncConnectionFailed:@"This runtime does not support UNC joins for this game mode."];return;}
    // A route left over from an earlier join would make every call below refuse; the client is at its menu, so end it.
    if(uncStop)uncStop();
    [_joinWatch cancel];
    fprintf(stderr,"[unc-session] game loaded, finding a route to the server\n");
    // The PIN chosen in the list is used for the first request only; a refused PIN is asked for again below.
    NSString *firstPin=_uncPin;_uncPin=nil;   // attempt() keeps the PIN of the request in flight in _uncPin
    // Resolve after startup, so the route's NAT socket stays fresh. Nothing reaches the game until a route is
    // ready, so a refused PIN can ask again over the running game and start a new request.
    __block void (^attempt)(NSString *)=nil;
    attempt=^(NSString *pin){
    if(self->_gameEnded || generation!=self->_joinGeneration){attempt=nil;return;}
    const BOOL sentPIN=pin.length>0;   // not the PIN itself: the completion below must not keep it
    // Held until the join, and its relay fallback, is over: the fallback asks again for a private server.
    self->_uncPin=sentPIN?[pin copy]:nil;
    self->_uncSession=[BO2UNCSession new];
    [self->_uncSession resolveServer:self->_uncServerID mode:self->_uncDirectoryMode pin:pin relay:NO
        completion:^(BO2UNCRoute *route,NSError *failure){
        if(self->_gameEnded || generation!=self->_joinGeneration){attempt=nil;return;}
        self->_uncSession=nil;
        if(!route) {
            self->_uncPin=nil;   // a PIN asked for again is stored by the next attempt
            // A wrong PIN, or a server that turned out to be private, may be asked again; the player decides. A search
            // never stops to ask (it moves on to the next server). A PIN lock-out, or a PIN refused as missing after one
            // was sent, is final.
            if(failure.code==BO2UNCErrorRateLimited){self->_quickActive=NO;self->_quickRows=nil;}
            const BOOL ask=!self->_quickActive && (failure.code==BO2UNCErrorPINWrong || (failure.code==BO2UNCErrorPINRequired && !sentPIN));
            if(ask) {
                [self askUNCPin:failure.localizedDescription submit:^(NSString *entered){if(attempt)attempt(entered);}
                    cancel:^{attempt=nil;[self uncConnectionFailed:@"PIN entry was cancelled, so the join was not made."];}];
                return;
            }
            attempt=nil;
            [self uncConnectionFailed:failure.localizedDescription?:@"No route to the server was found."];return;
        }
        attempt=nil;   // a route is ready: no further PIN attempts
        // Every early return below must leave no PIN behind: it is put back only for the relay watch at the end.
        NSString *relayPin=self->_uncPin;self->_uncPin=nil;
        if(self->_rejoining && self->_rejoinLobbyOnly && !route.lobby) {
            [self uncConnectionFailed:@"The server has already left its lobby."];return;
        }
        fprintf(stderr,"[unc-session] %s route ready, map %s, format %s\n",route.relay?"relay":"direct",
            [route.serverInfo[@"mapname"] description].UTF8String?:"",[route.serverInfo[@"netfieldchk"] description].UTF8String?:"");
        if(!route.lobby && !BO2UNCHasMapFiles(game,route.serverInfo[@"mapname"],route.serverInfo[@"mode"])) {
            [self uncConnectionFailed:@"The server's current map is not installed."];return;
        }
        NSString *checksum=route.serverInfo[@"netfieldchk"];
        self->_uncLobby=route.lobby;
        if(route.lobby) {
            // The host is in its lobby: join its party (the guest runs the prober), no map notification.
            if(![self uncLobbiesEnabled] || !joinLobby || !lobbyPoll){[self uncConnectionFailed:@"This runtime cannot join a UNC lobby yet."];return;}
            if(![@[@"1437611153",@"71093125"] containsObject:checksum?:@""] ||
               !compat(checksum.intValue) || !joinLobby(route.socketFD,route.host.UTF8String,route.port)) {
                [self uncConnectionFailed:@"This server's connection format is not supported."];return;
            }
            fprintf(stderr,"[unc-session] lobby join requested\n");
            self->_joinPin=relayPin;
            [self watchUNCLobby:lobbyPoll generation:generation];
        } else {
            if(![@[@"1437611153",@"71093125"] containsObject:checksum?:@""] ||
               !compat(checksum.intValue) || !map([route.serverInfo[@"mapname"] UTF8String],[route.serverInfo[@"gametype"] UTF8String]) ||
               !uncStart(route.socketFD,route.host.UTF8String,route.port)) {
                [self uncConnectionFailed:@"This server's connection format is not supported."];return;
            }
            NSString *command=[NSString stringWithFormat:@"connect %@:%u",route.host,(unsigned)route.port];
            self->_joinLogStart=RunLogSize();
            QueueConnect(handle,queue,command,!self->_uncZombies,0);
            fprintf(stderr,"[unc-session] connect queued\n");
            // The join has worked when the client is in the match: watch its connection state. A runtime without the state
            // word cannot tell, so the notice just goes, as it always did.
            self->_joinPin=relayPin.length?[relayPin copy]:nil;
            if(ClientState(handle,!self->_uncZombies)!=UINT32_MAX) {
                self->_joinWatch=[BO2UNCJoinWatch new];[self->_joinWatch beginAt:NowMs()];
                if(self->_uncBusy)[self showUNCNotice:[[self uncJoinNotice] stringByAppendingString:@" Connecting to the server."] cancellable:YES];
            } else [self uncJoined];
        }
        // A direct route whose host never answers (usually one on the player's own network) falls back to the relay once.
        if(!route.relay && !(watchDirect && relayBegin && relayReady && relayFailed))
            fprintf(stderr,"[unc-session] this runtime has no relay fallback: direct route only\n");
        if(!route.relay && watchDirect && relayBegin && relayReady && relayFailed && watchDirect(route.punchAcknowledged)) {
            self->_uncPin=relayPin;
            [self watchUNCRelayRoute:relayBegin ready:relayReady failed:relayFailed
                lobby:route.lobby map:route.serverInfo[@"mapname"] checksum:route.serverInfo[@"netfieldchk"] generation:generation];
        }
    }];
    };
    attempt(firstPin);
}

#include "UNCMatchMenu.inc"
