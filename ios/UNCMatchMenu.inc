// Lobby membership comes from the guest's replicated party, never from a
// directory punch or a connection probe. A closed lobby stops sending updates.
- (void)stopUNCListing {
    if(_publisher)[self clearUNCNotice];
    if(_hostObserver)[NSNotificationCenter.defaultCenter removeObserver:_hostObserver];
    _hostObserver=nil;
    [_publisher stop];_publisher=nil;
    _hostPlaying=NO;_hostStarting=NO;_hostDeadline=0;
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
}
- (void)publishUNCHostDecision {
    NSString *event=[NSString stringWithFormat:@"H\t%@\t%@\n%@",_hostName?@"open":@"cancel",_hostTicket,
        _onlineRequested?@"A\tsteam\tonline\n":@""];
    void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
    if (publish) publish(event.UTF8String);
}
- (void)presentUNCHostSetup:(NSString *)ticket {
    if (_uncZombies || !ticket.length || ticket.length>12 ||
        [ticket rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location!=NSNotFound)
        return;
    if ([_hostTicket isEqual:ticket]) {
        if (!_publisher) [self publishUNCHostDecision];
        return;
    }
    [self endUNCMatch];
    _hostTicket=[ticket copy];
    [_menuRequest cancel];_menuRequest=nil;_findPopular=NO;
    BO2UNCHostForm *form=[BO2UNCHostForm new];
    NSString *player=_uncPlayerName.length?_uncPlayerName:@"iOS Player";
    form.initialName=[player stringByAppendingString:@"'s lobby"];
    __weak ModePicker *weakSelf=self;
    form.completion=^(NSString *name,NSString *pin){
        ModePicker *owner=weakSelf;
        if (!owner || ![owner uncRunning] || ![owner->_hostTicket isEqual:ticket]) return;
        owner->_hostName=[name copy];
        owner->_hostPIN=[pin copy];
        [owner publishUNCHostDecision];
    };
    UINavigationController *sheet=[[UINavigationController alloc] initWithRootViewController:form];
    sheet.modalPresentationStyle=UIModalPresentationCustom;
    sheet.transitioningDelegate=form;
    sheet.modalInPresentation=YES;
    sheet.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    sheet.preferredContentSize=CGSizeMake(420,305);
    sheet.view.tintColor=[UIColor colorWithRed:1 green:0.64 blue:0.27 alpha:1];
    [self presentViewController:sheet animated:YES completion:nil];
}
- (void)receiveUNCParty:(NSString *)message {
    NSArray<NSString *> *fields=[message componentsSeparatedByString:@":"];
    if(fields.count!=6 || ![_hostTicket isEqual:fields[0]] || !_hostName.length ||
       _uncZombies || _uncBusy || [self uncRouteOpen]!=0 || _inLobby ||
       UIApplication.sharedApplication.applicationState!=UIApplicationStateActive)return;
    NSInteger count=fields[1].integerValue;
    NSString *map=fields[3],*mode=fields[4];
    BOOL starting=[fields[2] isEqual:@"1"];
    // A final UI sample during teardown must not replace the load deadline
    // with the short lobby timeout. A continuing lobby will send another.
    if(_publisher && _hostPlaying)return;
    if(_publisher && _hostStarting && !starting){
        _hostStarting=NO;
        fprintf(stderr,"[unc-host] holding launch across final menu sample\n");
        return;
    }
    if(!map.length || !mode.length || count<1 || count>18 ||
       ![map hasPrefix:@"mp_"] || [mode.lowercaseString isEqual:@"k9"] ||
       [mode.lowercaseString isEqual:@"party"] || !BO2UNCHasMapFiles(_gameFiles,map,@"mp")){
        fprintf(stderr,"[unc-host] unsupported party %s\n",message.UTF8String);
        if(_publisher)[self stopUNCListing];
        void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
        if (publish) publish("H\tstatus\tCHOOSE AN INSTALLED MP MAP AND MODE\n");
        return;
    }
    if(!_publisher){
        ++_joinGeneration;
        [self clearStay];[self clearUNCNotice];
        _quickActive=NO;_quickRows=nil;_findPopular=NO;
        [_joinWatch cancel];[_menuRequest cancel];_menuRequest=nil;
        _publisher=[BO2UNCMatchPublisher new];
        [_publisher startWithHandle:_game map:map mode:mode name:_hostName pin:_hostPIN];
        __weak ModePicker *weakSelf=self;
        _hostObserver=[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){[weakSelf stopUNCListing];}];
        fprintf(stderr,"[unc-host] waiting room %s\n",message.UTF8String);
    }
    _hostStarting=starting;
    _hostDeadline=NowMs()+(starting?120000:9000);
    _hostPlaying=NO;
    [_publisher updateMap:map mode:mode players:count starting:starting active:NO];
    _hostMap=map;_hostMode=mode;_hostPlayers=count;
    NSString *status=_publisher.status.uppercaseString ?: @"CONNECTING";
    NSString *data=[NSString stringWithFormat:@"H\tstatus\t%@\n%@",status,_onlineRequested?@"A\tsteam\tonline\n":@""];
    void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
    if(publish)publish(data.UTF8String);
}
- (void)tickUNCParty {
    const uint32_t state=ClientState(_game,YES);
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
    }else if(_hostPlaying || NowMs()>_hostDeadline){
        fprintf(stderr,"[unc-host] closing host state=%u playing=%d\n",state,_hostPlaying);
        [self stopUNCListing];
    }
}
