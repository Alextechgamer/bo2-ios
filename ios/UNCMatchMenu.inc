// Lobby membership comes from the guest's replicated party, never from a
// directory punch or a connection probe. A closed lobby stops sending updates.
- (void)endUNCMatch {
    if(_hostObserver)[NSNotificationCenter.defaultCenter removeObserver:_hostObserver];
    _hostObserver=nil;
    [_publisher stop];_publisher=nil;
    _hostPlaying=NO;_hostDeadline=0;
    if(!_gameEnded && _guestMenu){
        void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
        if(publish)publish(_onlineRequested?"I\tstatus\tREFRESH\nA\tsteam\tonline\n":"I\tstatus\tREFRESH\n");
    }
}
- (void)receiveUNCParty:(NSString *)message {
    NSArray<NSString *> *fields=[message componentsSeparatedByString:@":"];
    if(fields.count!=5 || _uncZombies || _uncBusy || [self uncRouteOpen]!=0 || _inLobby)return;
    NSInteger count=fields[0].integerValue;
    NSString *map=fields[2],*mode=fields[3];
    BOOL starting=[fields[1] isEqual:@"1"] && count>=2;
    if(!map.length || !mode.length || count<1 || count>18 ||
       ![map hasPrefix:@"mp_"] || [mode.lowercaseString isEqual:@"k9"] ||
       [mode.lowercaseString isEqual:@"party"] || !BO2UNCHasMapFiles(_gameFiles,map,@"mp")){
        fprintf(stderr,"[unc-host] unsupported party %s\n",message.UTF8String);
        if(_publisher)[self endUNCMatch];
        return;
    }
    if(!_publisher){
        ++_joinGeneration;
        [self clearStay];[self clearUNCNotice];
        _quickActive=NO;_quickRows=nil;_findPopular=NO;
        [_joinWatch cancel];[_menuRequest cancel];_menuRequest=nil;
        _publisher=[BO2UNCMatchPublisher new];
        [_publisher startWithHandle:_game map:map mode:mode];
        __weak ModePicker *weakSelf=self;
        _hostObserver=[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){[weakSelf endUNCMatch];}];
        fprintf(stderr,"[unc-host] waiting room %s\n",message.UTF8String);
    }
    _hostDeadline=NowMs()+(starting?120000:9000);
    _hostPlaying=NO;
    [_publisher updateMap:map mode:mode players:count starting:starting active:NO];
    _hostMap=map;_hostMode=mode;
    NSString *status=[_publisher.status hasPrefix:@"Live"]?@"LIVE":
        [_publisher.status hasSuffix:@"…"]?@"CONNECTING":_publisher.status.uppercaseString;
    NSString *data=[NSString stringWithFormat:@"H\tstatus\t%@\n%@",status,_onlineRequested?@"A\tsteam\tonline\n":@""];
    void (*publish)(const char *)=[self gameFunction:"bo2_unc_menu_data"];
    if(publish)publish(data.UTF8String);
}
- (void)tickUNCParty {
    if(ClientState(_game,YES)==10){
        if(!_hostPlaying){
            [_publisher updateMap:_hostMap mode:_hostMode players:1 starting:NO active:YES];
            _hostPlaying=YES;
        }
    }else if(_hostPlaying || NowMs()>_hostDeadline){
        [self endUNCMatch];
    }
}
