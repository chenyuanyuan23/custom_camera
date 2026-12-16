//
//  SLShotViewController.m
//

#import "SLShotViewController.h"
#import "SLBlurView.h"
#import "SLAvCaptureTool.h"
#import "SLShotFocusView.h"
#import "SLDelayPerform.h"
#import "SLToolMacro.h"
#import "UIView+SLFrame.h"
#import "SLAvCaptureFlashBar.h"

// TODO: 编辑暂时不考虑用原生做，否则Android一套iOS一套
//#import "SLEditVideoController.h"
//#import "SLEditImageController.h"

#define KMaxDurationOfVideo  30.0 //录制最大时长 s

// 兼容 SPM / CocoaPods 两种集成方式获取图标资源所在 bundle：
// - SwiftPM：资源经 .process 打进嵌套的 *_custom_camera_internal.bundle，需用 SWIFTPM_MODULE_BUNDLE
// - CocoaPods：s.resources 直接拷进主 App bundle，类所在 bundle 即可
static NSBundle *SLCameraResourceBundle(void) {
#if SWIFT_PACKAGE
    return SWIFTPM_MODULE_BUNDLE;
#else
    return [NSBundle bundleForClass:[SLShotViewController class]];
#endif
}

@interface SLShotViewController ()<SLAvCaptureToolDelegate>
{
    dispatch_source_t _gcdTimer; //计时器
    NSTimeInterval _durationOfVideo;  //录制视频的时长
    BOOL _didInitialFocus; //是否已按最终尺寸做过初始对焦
    BOOL _isTakingPhoto; //已触发拍照，防止连按（拍完会停相机，0.25 秒后才关页面）
    id _duoOrientObserver; // 30501：Duo 设备方向通知观察者（翻 180° 视图尺寸不变时的兜底）
    id _duoHingeInteraction; // 30501：UIHingeInteraction（iOS 27.1+），铰链状态变化时重算内外屏；声明为 id 避开部署版本的版本保护告警
    NSInteger _duoLastRefreshIface; // 30501：上次 refresh 日志时的界面方向，变了才打
}


@property (nonatomic, strong) SLAvCaptureTool *avCaptureTool; //摄像头采集工具
@property (nonatomic, strong) UIImageView *captureView; // 捕获预览视图

@property (nonatomic, strong) UIButton *switchCameraBtn; // 切换前后摄像头
@property (nonatomic, strong) UIButton *backBtn;

@property (nonatomic, strong) SLBlurView *shotBtn; //拍摄按钮
@property (nonatomic, strong) UIView *whiteView; //白色圆心
@property (nonatomic, strong) CAShapeLayer *progressLayer; //环形进度条
@property (nonatomic, strong) CAShapeLayer *traceLayer; //环形进度条
@property (nonatomic, strong) UILabel *tipsLabel; //拍摄提示语  轻触拍照 长按拍摄
@property (nonatomic, strong) UILabel *timeLabel; //倒计时文本
@property (nonatomic, strong) UIButton *flashButton; //闪光灯按钮
@property (nonatomic, strong) SLAvCaptureFlashBar *flashBar;//闪光灯选择条

@property (nonatomic, assign) CGFloat currentZoomFactor; //当前焦距比例系数
@property (nonatomic, strong) SLShotFocusView *focusView;   //当前聚焦视图
@property (nonatomic, strong) UIVisualEffectView *backdropView;

@property (nonatomic, assign) BOOL isCoolingDown;
@property (nonatomic, strong) NSTimer *cooldownTimer;

@end

@implementation SLShotViewController

#pragma mark - OverWrite
- (void)viewDidLoad {
    [super viewDidLoad];
    [self setupUI];
    [self.avCaptureTool startRunning];
    //监听设备方向，旋转切换摄像头按钮
    [self.avCaptureTool addObserver:self forKeyPath:@"shootingOrientation" options:NSKeyValueObservingOptionNew context:nil];
    // 30501：Duo 设备（内外屏都注册，开合后要重算）。界面翻 180° 视图尺寸不变，布局与转向回调可能都不来，补设备方向通知（立即 + 0.7 秒后）
    if (self.duoDevice) {
        __weak typeof(self) ws = self;
        _duoLastRefreshIface = -1;
        [[UIDevice currentDevice] beginGeneratingDeviceOrientationNotifications];
        _duoOrientObserver = [[NSNotificationCenter defaultCenter] addObserverForName:UIDeviceOrientationDidChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
            [ws refreshDuoOrientation:@"devnotify"];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [ws refreshDuoOrientation:@"devnotify2"]; });
        }];
        // 30501：铰链回调作开合触发点（照 ios/Runner/LiveFoldLayoutPlugin.m installHingeInteractionIfAvailable）
        [self installDuoHingeInteraction];
        _avCaptureTool.duoRecheckHandler = ^{ [ws refreshDuoOrientation:@"recheck"]; };
    }
}
- (void)installDuoHingeInteraction {
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) {
        __weak typeof(self) ws = self;
        UIHingeInteraction *hi = [[UIHingeInteraction alloc] initWithUpdateHandler:^(UIHingeInteraction *interaction, UIHingeInteractionUpdate *update) {
            SLShotViewController *strongSelf = ws;
            if (!strongSelf || interaction != strongSelf->_duoHingeInteraction) { return; }
            SLDuoHingeState state = SLDuoHingeUnknown;
            UIHinge *hinge = update.hinge;
            if (hinge) {
                switch (hinge.status) {
                    case UIHingeStatusClosed: state = SLDuoHingeClosed; break;
                    case UIHingeStatusPartiallyOpen: state = SLDuoHingePartiallyOpen; break;
                    case UIHingeStatusFullyOpen: state = SLDuoHingeFullyOpen; break;
                    case UIHingeStatusUnknown:
                    default: state = SLDuoHingeUnknown; break;
                }
            }
            if (strongSelf->_avCaptureTool.duoHingeState != state) {
                strongSelf->_avCaptureTool.duoHingeState = state;
                NSLog(@"[30501] hinge state=%ld", (long)state);
            }
            [strongSelf refreshDuoOrientation:@"hinge"];
        }];
        _duoHingeInteraction = hi;
        [self.view addInteraction:hi];
    }
#endif
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
}
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (_gcdTimer) {
        dispatch_source_cancel(_gcdTimer);
        _gcdTimer = nil;
    }
    [_avCaptureTool stopRunning];
    [_avCaptureTool removeObserver:self forKeyPath:@"shootingOrientation"];
    if (_duoOrientObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:_duoOrientObserver];
        _duoOrientObserver = nil;
        [[UIDevice currentDevice] endGeneratingDeviceOrientationNotifications];
    }
    _avCaptureTool.duoRecheckHandler = nil;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) {
        if (_duoHingeInteraction) { [self.view removeInteraction:(UIHingeInteraction *)_duoHingeInteraction]; }
    }
#endif
    _duoHingeInteraction = nil;
    [SLDelayPerform sl_cancelDelayPerform];
}
//- (void)viewSafeAreaInsetsDidChange {
//    [super viewSafeAreaInsetsDidChange];
//    UIEdgeInsets insets = self.view.safeAreaInsets;
//}
- (BOOL)prefersStatusBarHidden {
    return YES;
}
- (BOOL)shouldAutorotate {
    return NO;
}
// 相机 UI 按竖屏布局，强制锁定竖屏：设备横屏时 present 也会被 iOS 旋到竖屏，避免横屏跑版。
// 切换镜头图标仍按设备朝向通过 KVO 旋转，不受影响。
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    return UIInterfaceOrientationPortrait;
}
// 控件 frame 在 setupUI 里只算一次；若 present 时正处于「横屏→竖屏」强制旋转过程中，
// setupUI 会用横屏 bounds 算出错误位置（预览高宽反、控件错位），且无回正机会。
// 这里在每次布局（含旋转完成后）按当前 bounds 重设 frame，保证最终竖屏下正确。#21580
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = self.view.bounds.size.width;
    CGFloat h = self.view.bounds.size.height;
    _captureView.frame = self.view.bounds;
    [_avCaptureTool updatePreviewFrame]; // 同步预览层 frame，否则预览高宽反/只显示一半
    _backdropView.frame = self.view.bounds;
    _backBtn.center = CGPointMake((w / 2 - 104 / 2.0) / 2.0, h - 90);
    _shotBtn.center = CGPointMake(w / 2.0, h - 90);
    _switchCameraBtn.center =
        CGPointMake((w / 2 + 104 / 2.0) + ((w / 2 - 104 / 2.0) / 2), h - 90);
    CGFloat statusH = [[UIApplication sharedApplication] statusBarFrame].size.height;
    if (_flashButton) {
        _flashButton.frame = CGRectMake(w - 34 - 28, statusH + 14, 28, 24);
    }
    if (_flashBar) {
        CGFloat barWidth = 28 * 4 + 36 * 3 + 12 * 2 + 18;
        _flashBar.frame =
            CGRectMake(w - barWidth - 22, statusH + (48 - 28 - 14), barWidth, 45);
    }
    if (_tipsLabel) {
        _tipsLabel.frame = CGRectMake((w - 140) / 2.0, _shotBtn.sl_y - 20 - 30, 140, 20);
    }
    if (_timeLabel) {
        _timeLabel.frame = CGRectMake((w - 140) / 2.0, _shotBtn.sl_y - 20 - 30, 140, 20);
    }
    // 初始对焦按视图最终尺寸的中心：iPhone Duo 内屏 viewDidLoad 时 view 仍是外屏尺寸；
    // 普通机型与原先按屏幕中心一致。
    if (!_didInitialFocus) {
        _didInitialFocus = YES;
        [self focusAtPoint:CGPointMake(w / 2.0, h / 2.0)];
    }
    // 30501：Duo 设备每次布局现算内外屏；非 Duo 不进
    if (self.duoDevice) { [self refreshDuoOrientation:@"layout"]; }
}
// 30501：转向完成后重设（触发点 B）
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    if (!self.duoDevice) { return; }
    __weak typeof(self) ws = self;
    [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) { [ws refreshDuoOrientation:@"transition"]; }];
}
// 30501：Duo 设备重算内外屏、重设预览方向 + 按钮朝向（值没变不写）；src 为触发来源
- (void)refreshDuoOrientation:(NSString *)src {
    if (!self.duoDevice) { return; }
    if (![src isEqualToString:@"recheck"]) { [_avCaptureTool resetDuoRecheck]; }
    if (@available(iOS 13.0, *)) { _avCaptureTool.hostScene = self.view.window.windowScene; }
    [_avCaptureTool applyPreviewOrientation];
    NSInteger iface = (NSInteger)UIInterfaceOrientationPortrait;
    if (@available(iOS 13.0, *)) { iface = self.view.window.windowScene ? self.view.window.windowScene.interfaceOrientation : UIInterfaceOrientationPortrait; }
    if (iface != _duoLastRefreshIface) {
        _duoLastRefreshIface = iface;
        NSLog(@"[30501] refresh src=%@ iface=%ld inner=%d", src, (long)iface, _avCaptureTool.duoInnerCached);
    }
    [self refreshSwitchButtonRotation];
}
- (void)dealloc {
    _avCaptureTool.delegate = nil;
    _avCaptureTool = nil;
    NSLog(@"拍摄视图释放");
}
#pragma mark - UI
- (void)setupUI {
    self.title = @"拍摄";
    self.view.backgroundColor = [UIColor whiteColor];

    [self.view addSubview:self.captureView];
    
    [self.view addSubview:self.backBtn];
    [self.view addSubview:self.shotBtn];
    [self.shotBtn.layer addSublayer:self.traceLayer];
    [self.view addSubview:self.switchCameraBtn];
    [self.view addSubview:self.flashButton];
    [self.view addSubview:self.backdropView];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 1), dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.45 animations:^{
            self.backdropView.alpha = 0;
        } completion:^(BOOL finished) {
            [self.backdropView removeFromSuperview];
        }];
    });
    [self.view addSubview:self.tipsLabel];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self.tipsLabel removeFromSuperview];
    });
}

#pragma mark - Getter
- (UIVisualEffectView *)backdropView {
    if (_backdropView == nil) {
        _backdropView = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
        _backdropView.frame = self.view.bounds;
        _backdropView.userInteractionEnabled = YES;
    }
    return _backdropView;
}
- (SLAvCaptureTool *)avCaptureTool {
    if (_avCaptureTool == nil) {
        _avCaptureTool = [[SLAvCaptureTool alloc] init];
        // 30501：必须在 preview 赋值（建预览层）之前
        _avCaptureTool.duoInnerPosture = self.duoInnerPosture;
        _avCaptureTool.duoDevice = self.duoDevice;
        _avCaptureTool.preview = self.captureView;
        _avCaptureTool.delegate = self;
        // 相机锁定竖屏，videoSize 始终用竖屏尺寸(短边为宽/长边为高)，
        // 避免横屏进入时按横屏尺寸算导致输出高宽反。#21580
        CGFloat sw = MIN(SL_kScreenWidth, SL_kScreenHeight);
        CGFloat sh = MAX(SL_kScreenWidth, SL_kScreenHeight);
        _avCaptureTool.videoSize = CGSizeMake(sw * 0.8, sh * 0.8);
        if (self.faceType == 1) {
            [_avCaptureTool switchsCamera:AVCaptureDevicePositionBack];
        } else {
            [_avCaptureTool switchsCamera:AVCaptureDevicePositionFront];
        }
        _avCaptureTool.flashMode = self.flashType;
    }
    return _avCaptureTool;
}
- (UIView *)captureView {
    if (_captureView == nil) {
        _captureView = [[UIImageView alloc] initWithFrame:self.view.bounds];
        _captureView.contentMode = UIViewContentModeScaleAspectFit;
        _captureView.backgroundColor = [UIColor blackColor];
        _captureView.userInteractionEnabled = YES;
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapFocusing:)];
        [_captureView addGestureRecognizer:tap];
        
        UIPinchGestureRecognizer  *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(pinchFocalLength:)];
        [_captureView addGestureRecognizer:pinch];
    }
    return _captureView;
}
- (UIButton *)backBtn {
    if (_backBtn == nil) {
        _backBtn = [[UIButton alloc] init];
        _backBtn.frame = CGRectMake(0, 0, 48, 48);
        _backBtn.center = CGPointMake((self.view.sl_width/2 - 104/2.0)/2.0, self.view.sl_height - 90);
        NSBundle *bundle = SLCameraResourceBundle();
        [_backBtn setImage:[UIImage imageNamed:@"ic_close" inBundle:bundle compatibleWithTraitCollection:nil] forState:UIControlStateNormal];
        [_backBtn addTarget:self action:@selector(backBtn:) forControlEvents:UIControlEventTouchUpInside];
    }
    return _backBtn;
}
- (UIView *)shotBtn {
    if (_shotBtn == nil) {
        CGFloat borderWidth = 2.5; // Width of the border
        CGFloat gap = 2; // Gap width between the border and the inner circle

        _shotBtn = [[SLBlurView alloc] init];
        _shotBtn.userInteractionEnabled = YES;
        _shotBtn.frame = CGRectMake(0, 0, 72, 72);
        _shotBtn.backgroundColor = [UIColor clearColor];
        _shotBtn.center = CGPointMake(self.view.sl_width/2.0, self.view.sl_height - 90);
        _shotBtn.clipsToBounds = YES;
        _shotBtn.layer.cornerRadius = _shotBtn.sl_width/2.0;

        // 白色外框
        CAShapeLayer *borderLayer = [CAShapeLayer layer];
        CGRect borderRect = CGRectInset(_shotBtn.bounds, gap, gap); // Create a smaller rect for the border
        borderLayer.path = [UIBezierPath bezierPathWithOvalInRect:borderRect].CGPath;
        borderLayer.fillColor = [UIColor clearColor].CGColor;
        borderLayer.strokeColor = [UIColor whiteColor].CGColor;
        borderLayer.lineWidth = borderWidth; // Double the border width for stroke drawing
        borderLayer.frame = _shotBtn.bounds;
        [_shotBtn.layer addSublayer:borderLayer];

        //轻触拍照，长按摄像
        UITapGestureRecognizer * tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(takePicture:)];
        [_shotBtn addGestureRecognizer:tap];
        UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(recordVideo:)];
        longPress.minimumPressDuration = 0.3;
        [_shotBtn addGestureRecognizer:longPress];

        //中心白色
        self.whiteView.frame = CGRectMake(0, 0, 59, 59);
        self.whiteView.center = CGPointMake(_shotBtn.sl_width/2.0, _shotBtn.sl_height/2.0);
        self.whiteView.layer.cornerRadius = self.whiteView.frame.size.width/2.0;
        // if (self.sourceType == 1) {
        //     self.whiteView.backgroundColor = [UIColor clearColor];
        // } else {
        // }
        self.whiteView.backgroundColor = [UIColor whiteColor];
        [_shotBtn addSubview:self.whiteView];
    }
    return _shotBtn;
}
- (UIButton *)switchCameraBtn {
    if (_switchCameraBtn == nil) {
        _switchCameraBtn = [[UIButton alloc] init];
        _switchCameraBtn.frame = CGRectMake(0, 0, 48, 48);
        _switchCameraBtn.center = CGPointMake((self.view.sl_width/2 + 104/2.0) + ((self.view.sl_width/2 - 104/2.0) / 2), self.view.sl_height - 90);
        NSBundle *bundle = SLCameraResourceBundle();
        [_switchCameraBtn setImage:[UIImage imageNamed:@"switch_camera" inBundle:bundle compatibleWithTraitCollection:nil] forState:UIControlStateNormal];
        [_switchCameraBtn addTarget:self action:@selector(switchCameraClicked:) forControlEvents:UIControlEventTouchUpInside];
    }
    return _switchCameraBtn;
}
- (UIView *)whiteView {
    if (_whiteView == nil) {
        _whiteView = [UIView new];
        _whiteView.backgroundColor = [UIColor whiteColor];
    }
    return _whiteView;
}
- (CAShapeLayer *)traceLayer {
    if (_traceLayer == nil) {
        //设置画笔路径
        UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(self.shotBtn.frame.size.width/2.0, self.shotBtn.frame.size.height/2.0) radius:self.shotBtn.frame.size.width/2.0 startAngle:- M_PI_2 endAngle:-M_PI_2 + M_PI * 2 clockwise:YES];
        //按照路径绘制圆环
        _traceLayer = [CAShapeLayer layer];
        _traceLayer.frame = _shotBtn.bounds;
        _traceLayer.fillColor = [UIColor clearColor].CGColor;
        _traceLayer.lineWidth = 12;
        //线头的样式
        _traceLayer.lineCap = kCALineCapButt;
        //圆环颜色
        _traceLayer.strokeColor = [[UIColor whiteColor] colorWithAlphaComponent:0.16].CGColor;
        _traceLayer.strokeStart = 0;
        _traceLayer.strokeEnd = 1;
        //path 决定layer将被渲染成何种形状
        _traceLayer.path = path.CGPath;
    }
    return _traceLayer;

}
- (CAShapeLayer *)progressLayer {
    if (_progressLayer == nil) {
        //设置画笔路径
        UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(self.shotBtn.frame.size.width/2.0, self.shotBtn.frame.size.height/2.0) radius:self.shotBtn.frame.size.width/2.0 startAngle:- M_PI_2 endAngle:-M_PI_2 + M_PI * 2 clockwise:YES];
        //按照路径绘制圆环
        _progressLayer = [CAShapeLayer layer];
        _progressLayer.frame = _shotBtn.bounds;
        _progressLayer.fillColor = [UIColor clearColor].CGColor;
        _progressLayer.lineWidth = 12;
        //线头的样式
        _progressLayer.lineCap = kCALineCapButt;
        //圆环颜色
        if (self.appType == 0) {
            _progressLayer.strokeColor = [UIColor colorWithRed:245.0/255.0 green:51.0/255.0 blue:87.0/255.0 alpha:1.0].CGColor;
        } else {
            // _progressLayer.strokeColor = [UIColor colorWithRed:255.0/255.0 green:146.0/255.0 blue:198.0/255.0 alpha:1.0].CGColor;
            NSString *cleanHex = [self.themeColor stringByReplacingOccurrencesOfString:@"#" withString:@""];
            unsigned int rgbValue = 0;
            NSScanner *scanner = [NSScanner scannerWithString:cleanHex];
            [scanner scanHexInt:&rgbValue];
            _progressLayer.strokeColor = [UIColor colorWithRed:((rgbValue & 0xFF0000) >> 16) / 255.0
                           green:((rgbValue & 0x00FF00) >> 8) / 255.0
                            blue:(rgbValue & 0x0000FF) / 255.0
                           alpha:1.0].CGColor;
        }
        _progressLayer.strokeStart = 0;
        _progressLayer.strokeEnd = 0;
        //path 决定layer将被渲染成何种形状
        _progressLayer.path = path.CGPath;
    }
    return _progressLayer;
}
- (SLShotFocusView *)focusView {
    if (_focusView == nil) {
        _focusView= [[SLShotFocusView alloc] initWithFrame:CGRectMake(0, 0, 60, 60)];
    }
    return _focusView;
}
- (UILabel *)tipsLabel {
    if (_tipsLabel == nil) {
        _tipsLabel = [[UILabel alloc] initWithFrame:CGRectMake((self.view.sl_width - 140)/2.0, self.shotBtn.sl_y - 20 - 30, 140, 20)];
        _tipsLabel.textColor = [UIColor whiteColor];
        _tipsLabel.font = [UIFont systemFontOfSize:14];
        _tipsLabel.textAlignment = NSTextAlignmentCenter;
        if (self.sourceType == 1) {
            _tipsLabel.text = @"点击拍照";
        } else if (self.sourceType == 2) {
            _tipsLabel.text = @"按住摄像";
        } else {
            _tipsLabel.text = @"轻触拍照，按住摄像";
        }
    }
    return  _tipsLabel;
}
- (UILabel *)timeLabel {
    if (!_timeLabel) {
        _timeLabel = [[UILabel alloc] initWithFrame:CGRectMake((self.view.sl_width - 140)/2.0, self.shotBtn.sl_y - 20 - 30, 140, 20)];
        _timeLabel.textColor = [UIColor whiteColor];
        _timeLabel.font = [UIFont systemFontOfSize:14];
        _timeLabel.textAlignment = NSTextAlignmentCenter;
        _timeLabel.text = @"00:00";
        _timeLabel.hidden = YES;
        [self.view addSubview:_timeLabel];
    }
    return _timeLabel;
}
- (UIButton *)flashButton {
    if (!_flashButton) {
        _flashButton = [UIButton buttonWithType:UIButtonTypeCustom];
        [_flashButton addTarget:self action:@selector(flashChange:) forControlEvents:UIControlEventTouchUpInside];
        _flashButton.frame = CGRectMake(self.view.sl_width - 34 - 28, [[UIApplication sharedApplication] statusBarFrame].size.height + 14, 28, 24);
        NSBundle *bundle = SLCameraResourceBundle();
        switch (self.flashType) {
            case 0:
                [_flashButton setImage:[UIImage imageNamed:@"flash_off" inBundle:bundle compatibleWithTraitCollection:nil] forState:UIControlStateNormal];
                break;
            case 1:
                [_flashButton setImage:[UIImage imageNamed:@"flash_on" inBundle:bundle compatibleWithTraitCollection:nil] forState:UIControlStateNormal];
                break;
            case 2:
                [_flashButton setImage:[UIImage imageNamed:@"flash_auto" inBundle:bundle compatibleWithTraitCollection:nil] forState:UIControlStateNormal];
                break;
        }
        
        [self.view addSubview:_flashButton];
    }
    return _flashButton;
}
- (SLAvCaptureFlashBar *)flashBar {
    if (!_flashBar) {
        CGFloat width = 28 * 4 + 36 * 3 + 12 * 2 + 18;
        _flashBar = [[SLAvCaptureFlashBar alloc] initWithFrame:CGRectMake(self.view.sl_width - width - 22, [[UIApplication sharedApplication] statusBarFrame].size.height + (48 - 28 - 14), width, 45) type:self.avCaptureTool.flashMode];
        __weak SLShotViewController *weakSelf = self;
        _flashBar.onChooseFlashCompleted = ^(NSInteger type) {
            weakSelf.flashButton.hidden = NO;
            weakSelf.avCaptureTool.flashMode = type;
            self.flashType = type;
            switch (weakSelf.avCaptureTool.flashMode) {
                case AVCaptureFlashModeOff: {
                    NSBundle *bundle = SLCameraResourceBundle();
                    [weakSelf.flashButton setImage:[UIImage imageNamed:@"flash_off" inBundle:bundle compatibleWithTraitCollection:nil] forState:UIControlStateNormal];
                    break;
                }
                case AVCaptureFlashModeAuto: {
                    NSBundle *bundle = SLCameraResourceBundle();
                    [weakSelf.flashButton setImage:[UIImage imageNamed:@"flash_auto" inBundle:bundle compatibleWithTraitCollection:nil] forState:UIControlStateNormal];
                    break;
                }
                case AVCaptureFlashModeOn: {
                    NSBundle *bundle = SLCameraResourceBundle();
                    [weakSelf.flashButton setImage:[UIImage imageNamed:@"flash_on" inBundle:bundle compatibleWithTraitCollection:nil] forState:UIControlStateNormal];
                    break;
                }
            }

        };
        _flashBar.layer.zPosition = 100;
        _flashBar.hidden = YES;
        [self.view addSubview:_flashBar];
    }
    return _flashBar;
}

#pragma mark - HelpMethods
//开始计时录制
- (void)startTimer{
    [self.tipsLabel removeFromSuperview];
    /** 创建定时器对象
     * para1: DISPATCH_SOURCE_TYPE_TIMER 为定时器类型
     * para2-3: 中间两个参数对定时器无用
     * para4: 最后为在什么调度队列中使用
     */
    _gcdTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(0, 0));
    /** 设置定时器
     * para2: 任务开始时间
     * para3: 任务的间隔
     * para4: 可接受的误差时间，设置0即不允许出现误差
     * Tips: 单位均为纳秒
     */
    //定时器延迟时间
    NSTimeInterval delayTime = 0.f;
    //定时器间隔时间
    NSTimeInterval timeInterval = 0.1f;
    //设置开始时间
    dispatch_time_t startDelayTime = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delayTime * NSEC_PER_SEC));
    dispatch_source_set_timer(_gcdTimer, startDelayTime, timeInterval * NSEC_PER_SEC, 0.1 * NSEC_PER_SEC);
    /** 设置定时器任务
     * 可以通过block方式
     * 也可以通过C函数方式
     */
    //    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_gcdTimer, ^{
        self->_durationOfVideo+= timeInterval;
        SL_DISPATCH_ON_MAIN_THREAD((^{
            if (self->_durationOfVideo == 0) return;
            self.timeLabel.hidden = NO;
            //主线程更新UI
            self.progressLayer.strokeEnd = self->_durationOfVideo/KMaxDurationOfVideo;
            int duration = ceil(self->_durationOfVideo);
            self.timeLabel.text = [NSString stringWithFormat:@"00:%02d", duration - 1];
        }));
        
        if(self->_durationOfVideo > KMaxDurationOfVideo) {
            NSLog(@"时长 %f", self->_durationOfVideo);
            SL_DISPATCH_ON_MAIN_THREAD(^{
                self.progressLayer.strokeEnd = 1;
                //暂停定时器
                // dispatch_suspend(_gcdTimer);
                //取消计时器
                dispatch_source_cancel(self->_gcdTimer);
                self->_durationOfVideo = 0;
                [self.progressLayer removeFromSuperlayer];
                //停止录制
                [self.avCaptureTool stopRecordVideo];
                [self.avCaptureTool stopRunning];
                self.timeLabel.hidden = YES;
            });
        }
    });
    // 启动任务，GCD计时器创建后需要手动启动
    dispatch_resume(_gcdTimer);
}

#pragma mark - EventsHandle
//返回
- (void)backBtn:(UIButton *)btn {
    self.flutterResult(nil);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.25 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [self dismissViewControllerAnimated:YES completion:nil];
    });
}
//闪光灯
- (void)flashChange:(UIButton *)btn {
    btn.hidden = YES;
    self.flashBar.hidden = NO;
}
//聚焦手势
- (void)tapFocusing:(UITapGestureRecognizer *)tap {
    //如果没在运行，取消聚焦
    if(!self.avCaptureTool.isRunning) {
        return;
    }
    CGPoint point = [tap locationInView:self.captureView];
//    if(point.y > self.shotBtn.sl_y || point.y < self.switchCameraBtn.sl_y + self.switchCameraBtn.sl_height) {
//        return;
//    }
    [self focusAtPoint:point];
}
//设置焦点视图位置
- (void)focusAtPoint:(CGPoint)point {
    self.focusView.center = point;
    [self.focusView removeFromSuperview];
    [self.view addSubview:self.focusView];
    self.focusView.transform = CGAffineTransformMakeScale(1.3, 1.3);
    [UIView animateWithDuration:0.5 animations:^{
        self.focusView.transform = CGAffineTransformIdentity;
    }];
    [self.avCaptureTool focusAtPoint:point];
    SL_WeakSelf;
    [SLDelayPerform sl_startDelayPerform:^{
        [weakSelf.focusView removeFromSuperview];
    } afterDelay:1.0];
}
//调节焦距 手势
- (void)pinchFocalLength:(UIPinchGestureRecognizer *)pinch {
    if(pinch.state == UIGestureRecognizerStateBegan) {
        self.currentZoomFactor = self.avCaptureTool.videoZoomFactor;
    }
    if (pinch.state == UIGestureRecognizerStateChanged) {
        self.avCaptureTool.videoZoomFactor = self.currentZoomFactor * pinch.scale;
    }
}


- (void)switchCameraClicked:(id)sender {
    // 检查是否处于冷却期
    if (self.isCoolingDown) {
        NSLog(@"Camera switch is cooling down.");
        return;
    }

    // 根据当前摄像头位置切换摄像头
    if (self.avCaptureTool.devicePosition == AVCaptureDevicePositionFront) {
        [self.avCaptureTool switchsCamera:AVCaptureDevicePositionBack];
        self.faceType = 1;
    } else if (self.avCaptureTool.devicePosition == AVCaptureDevicePositionBack) {
        [self.avCaptureTool switchsCamera:AVCaptureDevicePositionFront];
        self.faceType = 2;
    }

    // 开始冷却时间
    [self startCooldown];
}
- (void)startCooldown {
    self.isCoolingDown = YES;
    // 设置冷却时间，比如 1 秒
    self.cooldownTimer = [NSTimer scheduledTimerWithTimeInterval:0.3 target:self selector:@selector(endCooldown) userInfo:nil repeats:NO];
}

- (void)endCooldown {
    self.isCoolingDown = NO;
    [self.cooldownTimer invalidate];
    self.cooldownTimer = nil;
}
//轻触拍照
- (void)takePicture:(UITapGestureRecognizer *)tap {
    if (self.sourceType == 2 || _isTakingPhoto) {
        return;
    }
    _isTakingPhoto = YES;
    self.switchCameraBtn.userInteractionEnabled = NO;
    self.backBtn.userInteractionEnabled = NO;
    if (![self.avCaptureTool outputPhoto]) {
        //这次没拍成，恢复按钮，否则用户会被卡在拍摄页
        _isTakingPhoto = NO;
        self.switchCameraBtn.userInteractionEnabled = YES;
        self.backBtn.userInteractionEnabled = YES;
        return;
    }
    NSLog(@"拍照");
}
//长按摄像 小视频
- (void)recordVideo:(UILongPressGestureRecognizer *)longPress {
    if (self.sourceType == 1) {
        return;
    }
    switch (longPress.state) {
        case UIGestureRecognizerStateBegan:{
            self.switchCameraBtn.hidden = YES;
            self.backBtn.hidden = YES;
            self.whiteView.sl_size = CGSizeMake(24, 24);
            self.whiteView.center = CGPointMake(self.shotBtn.sl_width/2.0, self.shotBtn.sl_height/2.0);
            self.whiteView.layer.cornerRadius = self.whiteView.sl_width/2.0;
            //开始计时
            [self startTimer];
            //添加进度条
            [self.shotBtn.layer addSublayer:self.progressLayer];
            self.progressLayer.strokeEnd = 0;
            NSString *outputVideoFielPath = [NSTemporaryDirectory() stringByAppendingString:[NSString stringWithFormat:@"custom_camera_video_%.0f.mp4", [[NSDate date] timeIntervalSince1970]]];
            //开始录制视频
            [self.avCaptureTool startRecordVideoToOutputFileAtPath:outputVideoFielPath recordType:SLAvCaptureTypeAv];
        }
            NSLog(@"开始摄像");
            break;
        case UIGestureRecognizerStateChanged:{
        }
//            NSLog(@"正在摄像");
            break;
        case UIGestureRecognizerStateEnded:{
            NSLog(@"结束摄像");
            self.switchCameraBtn.hidden = NO;
            self.backBtn.hidden = NO;
            self.whiteView.sl_size = CGSizeMake(60, 60);
            self.whiteView.center = CGPointMake(self.shotBtn.sl_width/2.0, self.shotBtn.sl_height/2.0);
            self.whiteView.layer.cornerRadius = self.whiteView.sl_width/2.0;
            //取消计时器
            dispatch_source_cancel(self->_gcdTimer);
            self->_durationOfVideo = 0;
            self.progressLayer.strokeEnd = 0;
            [self.progressLayer removeFromSuperlayer];
            //结束录制视频
            [self stopRecord];
        }
            break;
        default:
//            NSLog(@"摄像状态 %ld", (long)longPress.state);
            break;
    }
}
- (void)stopRecord {
    if (self.avCaptureTool.isIniting) {
        NSLog(@"摄像还在init 等一下...");
        [SLDelayPerform sl_startDelayPerform:^{
            [self stopRecord];
        } afterDelay:0.1];
        return;
    }
    if ([self.avCaptureTool stopRecordVideo]) {
    [self.avCaptureTool stopRunning];
    } else {
        self.timeLabel.hidden = YES;
    }
}
// KVO
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary<NSKeyValueChangeKey,id> *)change context:(void *)context {
    if ([keyPath isEqualToString:@"shootingOrientation"]) {
        [self refreshSwitchButtonRotation];
    }
}
// 30501：切镜头按钮按有效拍摄方向旋转（原 KVO 内逻辑抽出；KVO、布局、转向完成都调）
- (void)refreshSwitchButtonRotation {
    UIDeviceOrientation deviceOrientation = [_avCaptureTool effectiveShootingOrientation];
    if (_avCaptureTool.duoInnerCached) {
        UIInterfaceOrientation iface = UIInterfaceOrientationPortrait;
        if (@available(iOS 13.0, *)) {
            iface = self.view.window.windowScene ? self.view.window.windowScene.interfaceOrientation : UIInterfaceOrientationPortrait;
        }
        // 把机身方向换算成面板（界面）方向
        switch (iface) {
            case UIInterfaceOrientationLandscapeLeft:
                break;
            case UIInterfaceOrientationLandscapeRight:
                switch (deviceOrientation) {
                    case UIDeviceOrientationPortrait: deviceOrientation = UIDeviceOrientationPortraitUpsideDown; break;
                    case UIDeviceOrientationPortraitUpsideDown: deviceOrientation = UIDeviceOrientationPortrait; break;
                    case UIDeviceOrientationLandscapeLeft: deviceOrientation = UIDeviceOrientationLandscapeRight; break;
                    case UIDeviceOrientationLandscapeRight: deviceOrientation = UIDeviceOrientationLandscapeLeft; break;
                    default: break;
                }
                break;
            case UIInterfaceOrientationPortraitUpsideDown:
                switch (deviceOrientation) {
                    case UIDeviceOrientationLandscapeLeft: deviceOrientation = UIDeviceOrientationPortraitUpsideDown; break;
                    case UIDeviceOrientationPortrait: deviceOrientation = UIDeviceOrientationLandscapeLeft; break;
                    case UIDeviceOrientationLandscapeRight: deviceOrientation = UIDeviceOrientationPortrait; break;
                    case UIDeviceOrientationPortraitUpsideDown: deviceOrientation = UIDeviceOrientationLandscapeRight; break;
                    default: break;
                }
                break;
            default: // Portrait / Unknown：内屏面板相对机身转 90°
                switch (deviceOrientation) {
                    case UIDeviceOrientationLandscapeLeft: deviceOrientation = UIDeviceOrientationPortrait; break;
                    case UIDeviceOrientationPortrait: deviceOrientation = UIDeviceOrientationLandscapeRight; break;
                    case UIDeviceOrientationLandscapeRight: deviceOrientation = UIDeviceOrientationPortraitUpsideDown; break;
                    case UIDeviceOrientationPortraitUpsideDown: deviceOrientation = UIDeviceOrientationLandscapeLeft; break;
                    default: break;
                }
                break;
        }
    }
    [UIView animateWithDuration:0.3 animations:^{
        switch (deviceOrientation) {
            case UIDeviceOrientationPortrait:
                self.switchCameraBtn.transform = CGAffineTransformMakeRotation(0);
                break;
            case UIDeviceOrientationLandscapeLeft:
                self.switchCameraBtn.transform = CGAffineTransformMakeRotation(M_PI/2.0);
                break;
            case UIDeviceOrientationLandscapeRight:
                self.switchCameraBtn.transform = CGAffineTransformMakeRotation(-M_PI/2.0);
                break;
            case UIDeviceOrientationPortraitUpsideDown:
                self.switchCameraBtn.transform = CGAffineTransformMakeRotation(-M_PI);
                break;
            default:
                break;
        }
    }];
}

#pragma mark - SLAvCaptureToolDelegate  图片、音视频输出代理
//图片输出完成
- (void)captureTool:(SLAvCaptureTool *)captureTool didOutputPhoto:(UIImage *)image error:(NSError *)error {
    [self.avCaptureTool stopRunning];
    NSLog(@"拍照结束");
    if (self.flutterResult == nil) {
        return;
    }
    NSString *prefixPath = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *path = [NSString stringWithFormat:@"%@/custom_camera_image_%.0f.jpg", prefixPath, [[NSDate date] timeIntervalSince1970]];
    NSData *data = [self compressImage:image maxLen:1024 * 500];
    if ([data writeToURL:[NSURL fileURLWithPath:path] atomically:YES]) {
        NSDictionary *result = @{
            @"width": [NSNumber numberWithInt:image.size.width],
            @"height": [NSNumber numberWithInt:image.size.height],
            @"type": @1,
            @"origin_file_path": path,
            @"thumbnail_file_path": @"",
            @"flash_type": @(self.flashType),
            @"face_type": @(self.faceType),
        };
        self.flutterResult(result);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.25 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [self dismissViewControllerAnimated:NO completion:nil];
        });

    }

    // TODO: 编辑暂时不考虑用原生做，否则Android一套iOS一套
//    SLEditImageController * editViewController = [[SLEditImageController alloc] init];
//    editViewController.image = image;
//    editViewController.modalPresentationStyle = UIModalPresentationFullScreen;
//    [self presentViewController:editViewController animated:NO completion:nil];
}
//音视频输出完成
- (void)captureTool:(SLAvCaptureTool *)captureTool didFinishRecordingToOutputFileAtURL:(NSURL *)outputFileURL error:(NSError *)error {
    
    [self.avCaptureTool stopRunning];
    NSLog(@"结束录制");
    // TODO: 编辑暂时不考虑用原生做，否则Android一套iOS一套
//    SLEditVideoController * editViewController = [[SLEditVideoController alloc] init];
//    editViewController.videoPath = outputFileURL;
//    editViewController.modalPresentationStyle = UIModalPresentationFullScreen;
//    [self presentViewController:editViewController animated:NO completion:^{
//        NSString *result = error ? @"录制失败" : @"录制成功";s
//        NSLog(@"%@ %@", result , error.localizedDescription);
//        [SLAlertView showAlertViewWithText:result delayHid:1];
//    }];
    UIImage *image = [self thumbnailImageForVideo:outputFileURL];
    if (image != nil) {
        NSString *prefixPath = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *path = [NSString stringWithFormat:@"%@/custom_camera_image_%.0f.jpg", prefixPath, [[NSDate date] timeIntervalSince1970]];
        NSInteger duration = [self totalSecondForVideo:outputFileURL];
        NSData *data = [self compressImage:image maxLen:1024 * 500];
        if ([data writeToURL:[NSURL fileURLWithPath:path] atomically:YES]) {
            NSDictionary *result = @{
                @"width": [NSNumber numberWithInteger:image.size.width],
                @"height": [NSNumber numberWithInteger:image.size.height],
                @"type": @2,
                @"origin_file_path": outputFileURL.path,
                @"thumbnail_file_path": path,
                @"flash_type": @(self.flashType),
                @"face_type": @(self.faceType),
                @"duration": [NSNumber numberWithInteger:duration]
            };
            self.flutterResult(result);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.25 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                [self dismissViewControllerAnimated:NO completion:nil];
            });
        }

    }
    NSInteger fileSize = (NSInteger)[[NSFileManager defaultManager] attributesOfItemAtPath:outputFileURL.path error:nil].fileSize;
    NSLog(@"视频文件大小 === %.2fM",fileSize/(1024.0*1024.0));
}

//let image = self.thumbnailImageForVideo(videoURL: videoURL!)
//let compressData = self.compressImage(image: image!, maxLength: 1024 * 500)
//if (image != nil) {
//    let path = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true).first! + "/image_\(Int(Date().timeIntervalSince1970)).jpg"
//    let duration = self.totalSecondForVideo(videoURL: videoURL!)
//    if (duration == 0) {
//        return
//    }
//    do {
//        try compressData.write(to: URL(fileURLWithPath: path))
//        self.flutterResult!([
//            "width": Int(image!.size.width),
//            "height": Int(image!.size.height),
//            "type": 2,
//            "origin_file_path": videoURL!.path,
//            "thumbnail_file_path": path,
//            "duration": duration,
//        ])
//        DispatchQueue.main.asyncAfter(deadline: .now() + self.delayDismissTime, execute: {
//            self.dismiss(animated: false)
//        })
//    } catch {
//        print("写入文件失败")
//    }
//}


- (NSData *)compressImage:(UIImage *)image maxLen:(NSInteger)maxLength {
    NSInteger tempMaxLength = maxLength;
    CGFloat compression = 1;
    NSData *data = UIImageJPEGRepresentation(image, compression);
    if (data.length < tempMaxLength) {
        return data;
    }
    CGFloat max = 1;
    CGFloat min = 0;
    for (int i = 0; i < 6; i++) {
        compression = (max + min) / 2;
        data = UIImageJPEGRepresentation(image, compression);
        if (data.length < tempMaxLength * 0.9) {
            min = compression;
        } else if (data.length > tempMaxLength) {
            max = compression;
        } else {
            break;
        }
    }
    UIImage *resultImage = [UIImage imageWithData:data];
    if (data.length < tempMaxLength) {
        return data;
    }
    NSInteger lastDataLength = 0;
    while (data.length > tempMaxLength && data.length != lastDataLength) {
        lastDataLength = data.length;
        CGFloat ratio = tempMaxLength / data.length;
        CGSize size = CGSizeMake(resultImage.size.width * ratio, resultImage.size.height * ratio);
        UIGraphicsBeginImageContext(size);
        resultImage = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        data = UIImageJPEGRepresentation(image, 0.1);
    }
    return data;
}

- (UIImage *)thumbnailImageForVideo:(NSURL *)videoURL {
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:videoURL options:nil];
    AVAssetImageGenerator *assetImage = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
    assetImage.appliesPreferredTrackTransform = YES;
    assetImage.apertureMode = AVAssetImageGeneratorApertureModeEncodedPixels;
    CGImageRef imageRef = [assetImage copyCGImageAtTime:CMTimeMake(0, 50) actualTime:nil error:nil];
    UIImage *image = [UIImage imageWithCGImage:imageRef];
    CGImageRelease(imageRef);
    return image;
}

- (NSInteger)totalSecondForVideo:(NSURL *)videoURL {
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:videoURL options:nil];
    CMTime time = asset.duration;
    CGFloat sec = CMTimeGetSeconds(time);
    return floor(sec);
}

@end
