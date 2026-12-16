//
//  SLAvCaptureTool.h
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

///音视频捕获类型
typedef NS_ENUM(NSUInteger, SLAvCaptureType) {
    /// 音视频  默认
    SLAvCaptureTypeAv = 0,
    /// 纯视频 无音频
    SLAvCaptureTypeVideo,
    /// 音频
    SLAvCaptureTypeAudio
};

/// 30501：铰链状态（数值与 SDK UIHinge.h 相同，但不直接存 SDK 原值）
typedef NS_ENUM(NSInteger, SLDuoHingeState) {
    SLDuoHingeUnknown = 0,
    SLDuoHingeClosed = 1,
    SLDuoHingePartiallyOpen = 2,
    SLDuoHingeFullyOpen = 3
};

@class SLAvCaptureTool;
/// 捕获工具输出代理
@protocol SLAvCaptureToolDelegate <NSObject>
@optional
///  完成拍照 ，返回image
/// @param image 输出的图片
/// @param error 错误信息
- (void)captureTool:(SLAvCaptureTool *_Nonnull)captureTool didOutputPhoto:(UIImage *_Nullable)image error:(nullable NSError *)error;
///  完成音视频录制，返回临时文件地址
/// @param outputFileURL 文件地址
/// @param error 错误信息
- (void)captureTool:(SLAvCaptureTool *_Nonnull)captureTool didFinishRecordingToOutputFileAtURL:(NSURL *_Nullable)outputFileURL error:(nullable NSError *)error;

/// 实时输出采集的音视频样本  提供对外接口 方便自定义处理
/// @param captureTool captureTool
/// @param sampleBuffer 样本缓冲
/// @param connection 输入和输出之前的连接
- (void)captureTool:(SLAvCaptureTool *_Nonnull)captureTool didOutputVideoSampleBuffer:(CMSampleBufferRef _Nonnull )sampleBuffer fromConnection:(AVCaptureConnection *_Nonnull)connection;
- (void)captureTool:(SLAvCaptureTool *_Nonnull)captureTool didOutputAudioSampleBuffer:(CMSampleBufferRef _Nonnull )sampleBuffer fromConnection:(AVCaptureConnection *_Nonnull)connection;
@end

NS_ASSUME_NONNULL_BEGIN

// SLAvCaptureTool ----- 拆分为了 SLAvCaptureSession（采集） + SLAvWriterInput（录制） 两个工具类，方便扩展，实现的方式也略有不同
///音视频 采集 录制工具    配置都是默认的
@interface SLAvCaptureTool : NSObject

/// 摄像头采集内容预览视图  
@property (nonatomic, strong, nullable) UIView *preview;
/// 导出的视频宽高  默认设备宽高  已home键朝下为准
@property (nonatomic, assign) CGSize videoSize;
/// 摄像头是否正在运行
@property (nonatomic, assign, readonly) BOOL isRunning;
/// 摄像头方向 默认后置摄像头
@property (nonatomic, assign, readonly) AVCaptureDevicePosition devicePosition;
/// 闪光灯状态  默认是关闭的，即黑暗情况下拍照不打开闪光灯   （打开/关闭/自动）
@property (nonatomic, assign) AVCaptureFlashMode flashMode;
/// 当前焦距    默认最小值1  最大值6
@property (nonatomic, assign) CGFloat videoZoomFactor;
/// 捕获工具输出代理
@property (nonatomic, weak) id<SLAvCaptureToolDelegate> delegate;
/// 摄像头初始化状态
@property (nonatomic, assign) BOOL isIniting;
/// 30501：Duo 内屏：预览层连接方向按当前界面方向换算；必须在 preview 赋值（建预览层）之前设置
@property (nonatomic, assign) BOOL duoInnerPosture;

/// 30501：Duo 设备（内外屏都算）；必须在 preview 赋值（建预览层）之前设置
@property (nonatomic, assign) BOOL duoDevice;
/// 30501：铰链状态，初值 Unknown，由 VC 铰链回调写
@property (nonatomic, assign) SLDuoHingeState duoHingeState;
/// 30501：分割区未决时延迟重查走页面层刷新，由 VC 设置
@property (nonatomic, copy, nullable) void (^duoRecheckHandler)(void);
/// 30501：Duo 设备现算当前是否内屏（主线程）；判不出保持上次确认值，首次用提示值
- (BOOL)duoInnerNow;
/// 30501：最近一次确认的内屏姿态缓存（只读，不碰 UIKit）
@property (nonatomic, readonly) BOOL duoInnerCached;
/// 30501：重置分割区未决重查计数（非 recheck 来源的触发先调）
- (void)resetDuoRecheck;

/// 同步预览层(previewLayer) frame 到 preview 视图当前 bounds，朝向/尺寸变化后调用
- (void)updatePreviewFrame;
/// 30501：VC 所在窗口场景，Duo 内屏取界面方向用（VC 布局/转向时赋值）
@property (nonatomic, weak, nullable) UIWindowScene *hostScene API_AVAILABLE(ios(13.0));
/// 30501：Duo 内屏平放或未读到重力时按界面反推机身方向；非 Duo 原样返回 shootingOrientation
- (UIDeviceOrientation)effectiveShootingOrientation;
/// 30501：Duo 内屏重设预览方向（值没变不写不打日志）；非 Duo 直接返回
- (void)applyPreviewOrientation;
///启动捕获
- (void)startRunning;
///结束捕获
- (void)stopRunning;
/// 聚焦点  默认是连续聚焦模式  范围是在previewLayer上
- (void)focusAtPoint:(CGPoint)focalPoint;
/// 切换前/后置摄像头
- (void)switchsCamera:(AVCaptureDevicePosition)devicePosition;
/// 输出图片 拍照
/// @return 相机当前不可拍（启动中、已停止、被中断或没有可用连接）时返回 NO，且不会有拍照回调
- (BOOL)outputPhoto;
/// 开始录制视频  默认输出MP4
/// @param path 录制的音视频输出路径
/// @param avRecordType 录制视频类型
- (void)startRecordVideoToOutputFileAtPath:(NSString *)path recordType:(SLAvCaptureType)avRecordType;
/// 结束录制视频
- (BOOL)stopRecordVideo;
/// 开始录制音频 默认输出MP3
/// @param path 录制的音频输出路径
- (void)startRecordAudioToOutputFileAtPath:(NSString *)path;
/// 结束录制音频
- (void)stopRecordAudio;

@end

NS_ASSUME_NONNULL_END
