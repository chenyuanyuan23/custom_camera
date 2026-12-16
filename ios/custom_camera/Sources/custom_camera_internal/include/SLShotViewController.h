//
//  SLShotViewController.h
//

#import <UIKit/UIKit.h>
#import <Flutter/Flutter.h>

NS_ASSUME_NONNULL_BEGIN

/// 拍摄视图控制器
@interface SLShotViewController : UIViewController

@property (assign, nonatomic) NSInteger faceType;
@property (assign, nonatomic) NSInteger sourceType;
@property (assign, nonatomic) NSInteger appType;
@property (assign, nonatomic) NSInteger flashType;
/// 30501：进相机时的姿态提示（Duo 内屏=面板相对机身转 90°），仅作首次值；之后由原生按铰链/分割区现算
@property (assign, nonatomic) BOOL duoInnerPosture;
/// 30501：Duo 设备（内外屏都算）；开合后要重算内外屏
@property (assign, nonatomic) BOOL duoDevice;
@property (assign, nonatomic) NSString *themeColor;

@property (copy, nonatomic) FlutterResult flutterResult;


@end

NS_ASSUME_NONNULL_END
