#import <Metal/Metal.h>

typedef NS_ENUM(NSInteger, ModestModelStyle) {
    ModestModelStyleMaterials,
    ModestModelStyleSolid,
    ModestModelStyleWireframe
};

// The app knows only the controls and a Metal texture. SceneKit loads with ModelImport.bundle.
NS_ASSUME_NONNULL_BEGIN
@protocol ModestSceneSource <NSObject>
+ (nullable id<ModestSceneSource>)loadURL:(NSURL *)url directory:(NSURL *)directory device:(id<MTLDevice>)device
                   yaw:(double)yaw pitch:(double)pitch NS_SWIFT_NAME(load(url:directory:device:yaw:pitch:));
@property(nonatomic, readonly) NSInteger vertices;
@property(nonatomic, readonly) NSInteger meshes;
@property(nonatomic, readonly) double duration;
- (BOOL)render:(id<MTLCommandBuffer>)buffer texture:(id<MTLTexture>)texture
           yaw:(double)yaw pitch:(double)pitch zoom:(double)zoom pan:(CGPoint)pan
         style:(ModestModelStyle)style darkBackground:(BOOL)dark time:(double)time;
@end
NS_ASSUME_NONNULL_END
