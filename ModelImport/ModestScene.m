#import "../Sources/ModelSource.h"
#import <SceneKit/SceneKit.h>

SCNScene *ModestGLTFScene(NSURL *url, NSURL *directory);

static simd_quatf cameraRotation(double yaw, double pitch) {
    return simd_mul(simd_quaternion((float)yaw, (simd_float3){0,1,0}),
                    simd_quaternion((float)-pitch, (simd_float3){1,0,0}));
}

// Native import and offscreen rendering only. No SCNView, window, events or display link.
@interface ModestScene : NSObject <ModestSceneSource>
@end

@implementation ModestScene {
    SCNRenderer *_renderer;
    SCNNode *_eye;
    simd_float3 _center;
    double _radius, _distance, _start;
    id<MTLTexture> _color, _depth;
    NSMapTable<SCNGeometry *, NSArray<SCNMaterial *> *> *_materials;
    ModestModelStyle _style;
    SCNMaterial *_override;
    BOOL _dark;
}
@synthesize meshes = _meshes, vertices = _vertices, duration = _duration;

+ (instancetype)loadURL:(NSURL *)url directory:(NSURL *)directory device:(id<MTLDevice>)device
                    yaw:(double)yaw pitch:(double)pitch {
    @try {
        NSMutableDictionary *options = [@{
            SCNSceneSourceCreateNormalsIfAbsentKey: @YES,
            SCNSceneSourceConvertToYUpKey: @YES,
            SCNSceneSourceAnimationImportPolicyKey: SCNSceneSourceAnimationImportPolicyPlayUsingSceneTimeBase
        } mutableCopy];
        // Collada rejects assetDirectoryURLs even when it names the document's own folder.
        if (![url.URLByDeletingLastPathComponent isEqual:directory] && ![url.pathExtension.lowercaseString isEqual:@"dae"])
            options[SCNSceneSourceAssetDirectoryURLsKey] = @[directory];
        NSString *format = url.pathExtension.lowercaseString;
        SCNScene *scene = ([format isEqual:@"glb"] || [format isEqual:@"gltf"])
            ? ModestGLTFScene(url, directory) : [SCNScene sceneWithURL:url options:options error:nil];
        if (!scene) return nil;
        ModestScene *model = [[self alloc] initWithScene:scene device:device format:format];
        [model centerForYaw:yaw pitch:pitch];
        return model;
    } @catch (NSException *exception) {
        // Some system importers raise an exception instead of reporting an unreadable document.
        return nil;
    }
}

- (instancetype)initWithScene:(SCNScene *)scene device:(id<MTLDevice>)device format:(NSString *)format {
    if (!(self = [super init])) return nil;
    SCNNode *root = scene.rootNode;
    _start = [[scene attributeForKey:SCNSceneStartTimeAttributeKey] doubleValue];
    _duration = [[scene attributeForKey:SCNSceneEndTimeAttributeKey] doubleValue] - _start;
    __block BOOL lit = NO;
    [root enumerateHierarchyUsingBlock:^(SCNNode *node, BOOL *stop) {
        // Model I/O can return an all-zero transform for an untransformed Alembic mesh.
        if ([format isEqual:@"abc"] && node.transform.m44 == 0) node.transform = SCNMatrix4Identity;
        if (node.light) lit = YES;
        if (node.geometry) {
            // STL has no standard material. Keep both sides of a single surface visible.
            if ([format isEqual:@"stl"]) {
                SCNMaterial *material = [SCNMaterial material];
                material.diffuse.contents = [NSColor colorWithSRGBRed:0.66 green:0.73 blue:0.81 alpha:1];
                material.lightingModelName = SCNLightingModelLambert;
                material.doubleSided = YES;
                node.geometry.materials = @[material];
            }
            self->_meshes++;
            self->_vertices += [node.geometry geometrySourcesForSemantic:SCNGeometrySourceSemanticVertex].firstObject.vectorCount;
        }
        for (NSString *key in node.animationKeys) {
            SCNAnimation *animation = [node animationPlayerForKey:key].animation;
            animation.usesSceneTimeBase = YES;
            if (isfinite(animation.duration)) self->_duration = MAX(self->_duration, animation.duration);
        }
    }];
    SCNVector3 lo, hi;
    if (!_meshes || ![root getBoundingBoxMin:&lo max:&hi]) return nil;
    simd_float3 a = SCNVector3ToFloat3(lo), b = SCNVector3ToFloat3(hi);
    _center = (a + b) * 0.5f;
    _radius = simd_distance(a, b) * 0.5;
    _distance = _radius * 3.4;
    if (!isfinite(_radius) || _radius <= 0 || !isfinite(simd_length(_center))) return nil;
    if (!isfinite(_duration) || _duration < 0) _duration = 0;
    scene.background.contents = nil;
    _eye = [SCNNode node];
    _eye.camera = [SCNCamera camera];
    _eye.camera.projectionDirection = SCNCameraProjectionDirectionVertical;
    [root addChildNode:_eye];
    if (!lit) {
        [self addLight:SCNLightTypeAmbient intensity:300 pitch:0 yaw:0];
        [self addLight:SCNLightTypeDirectional intensity:595 pitch:-0.65 yaw:-0.65];
        [self addLight:SCNLightTypeDirectional intensity:330 pitch:-0.35 yaw:2.1];
    }
    _renderer = [SCNRenderer rendererWithDevice:device options:nil];
    _renderer.scene = scene;
    _renderer.pointOfView = _eye;
    _renderer.playing = NO;
    [_renderer prepareObject:scene shouldAbortBlock:nil];
    return self;
}

// Center the projected meshes once, on the import queue. Keep that pivot fixed while orbiting.
- (void)centerForYaw:(double)yaw pitch:(double)pitch {
    simd_quatf rotation = cameraRotation(yaw, pitch), inverse = simd_inverse(rotation);
    simd_float3 center = _center;
    float distance = _distance;
    __block simd_float2 minimum = {INFINITY, INFINITY}, maximum = {-INFINITY, -INFINITY};
    __block simd_float2 minScale = {1, 1}, maxScale = {1, 1};
    SCNNode *root = _renderer.scene.rootNode;
    [root enumerateHierarchyUsingBlock:^(SCNNode *node, BOOL *stop) {
        SCNVector3 lo, hi;
        if (![node.geometry getBoundingBoxMin:&lo max:&hi]) return;
        for (SCNNode *n = node; n; n = n.parentNode) if (n.hidden || n.opacity == 0) return;
        simd_float4x4 transform = [node simdConvertTransform:matrix_identity_float4x4 toNode:root];
        for (int i = 0; i < 8; ++i) {
            simd_float4 corner = {i & 1 ? hi.x : lo.x, i & 2 ? hi.y : lo.y, i & 4 ? hi.z : lo.z, 1};
            simd_float3 p = simd_act(inverse, simd_mul(transform, corner).xyz - center);
            if (p.z >= distance) continue;
            float scale = distance / (distance - p.z);
            simd_float2 point = p.xy * scale;
            for (int axis = 0; axis < 2; ++axis) {
                if (point[axis] < minimum[axis]) { minimum[axis] = point[axis]; minScale[axis] = scale; }
                if (point[axis] > maximum[axis]) { maximum[axis] = point[axis]; maxScale[axis] = scale; }
            }
        }
    }];
    // The near and far edges move by different amounts under perspective.
    simd_float2 offset = (minimum + maximum) / (minScale + maxScale);
    if (isfinite(simd_length(offset))) _center += simd_act(rotation, (simd_float3){offset.x, offset.y, 0});
}

- (void)addLight:(SCNLightType)type intensity:(CGFloat)power pitch:(CGFloat)pitch yaw:(CGFloat)yaw {
    SCNNode *node = [SCNNode node];
    node.light = [SCNLight light];
    node.light.type = type;
    node.light.intensity = power;
    node.eulerAngles = SCNVector3Make(pitch, yaw, 0);
    [_eye addChildNode:node];
}

// Shared meshes must have their original materials saved only once.
- (void)applyStyle:(ModestModelStyle)style darkBackground:(BOOL)dark {
    if (style == _style) {
        if (style == ModestModelStyleWireframe && dark != _dark)
            _override.emission.contents = dark ? NSColor.whiteColor : NSColor.blackColor;
        _dark = dark;
        return;
    }
    _style = style;
    _dark = dark;
    if (style == ModestModelStyleMaterials) {
        for (SCNGeometry *mesh in _materials) mesh.materials = [_materials objectForKey:mesh];
        _materials = nil;
        _override = nil;
        return;
    }
    if (!_materials) {
        _materials = [NSMapTable strongToStrongObjectsMapTable];
        [_renderer.scene.rootNode enumerateHierarchyUsingBlock:^(SCNNode *node, BOOL *stop) {
            SCNGeometry *mesh = node.geometry;
            if (!mesh || [self->_materials objectForKey:mesh]) return;
            [self->_materials setObject:mesh.materials forKey:mesh];
        }];
    }
    _override = [SCNMaterial material];
    _override.doubleSided = YES;
    if (style == ModestModelStyleWireframe) {
        _override.fillMode = SCNFillModeLines;
        _override.lightingModelName = SCNLightingModelConstant;
        _override.diffuse.contents = NSColor.blackColor;
        _override.emission.contents = dark ? NSColor.whiteColor : NSColor.blackColor;
    } else {
        _override.lightingModelName = SCNLightingModelLambert;
        // A USDA mesh can carry per-vertex display colors even without any textures.
        _override.shaderModifiers = @{SCNShaderModifierEntryPointSurface:
            @"_surface.diffuse = float4(0.55, 0.55, 0.55, 1.0);"};
    }
    for (SCNGeometry *mesh in _materials) mesh.materials = @[_override];
}

- (BOOL)render:(id<MTLCommandBuffer>)buffer texture:(id<MTLTexture>)texture
           yaw:(double)yaw pitch:(double)pitch zoom:(double)zoom pan:(CGPoint)pan
         style:(ModestModelStyle)style darkBackground:(BOOL)dark time:(double)time {
    @try {
        NSUInteger w = texture.width, h = texture.height;
        // SceneKit shades in linear light. The editor composites images as sRGB bytes.
        if (_color.parentTexture != texture) {
            _color = [texture newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB];
            if (!_color) return NO;
        }
        if (_depth.width != w || _depth.height != h) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:w height:h mipmapped:NO];
            d.storageMode = MTLStorageModePrivate;
            d.usage = MTLTextureUsageRenderTarget;
            _depth = [texture.device newTextureWithDescriptor:d];
            if (!_depth) return NO;
        }
        // Pan is measured in fractions of the viewport height. Zoom changes the lens,
        // keeping even the closest face in front of the camera at high magnification.
        double half = _radius * 1.12 * MAX(1.0, (double)h / w) / zoom;
        simd_quatf rotation = cameraRotation(yaw, pitch);
        _eye.simdOrientation = rotation;
        _eye.simdPosition = _center + simd_act(rotation, (simd_float3){-2 * pan.x * half, 2 * pan.y * half, _distance});
        SCNCamera *camera = _eye.camera;
        camera.zNear = _radius * 0.01;
        camera.zFar = _radius * 100;
        camera.fieldOfView = 360 / M_PI * atan(half / _distance);
        [self applyStyle:style darkBackground:dark];
        _renderer.sceneTime = _start + time;
        // The offscreen pass needs this camera and material state before the run loop commits it.
        [SCNTransaction flush];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = _color;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        double gray = dark ? 0.0072 : 0.89;   // sRGB 0.08 and 0.95
        pass.colorAttachments[0].clearColor = MTLClearColorMake(gray, gray, gray, 1);
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = _depth;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        [_renderer renderAtTime:time viewport:CGRectMake(0, 0, w, h) commandBuffer:buffer passDescriptor:pass];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}
@end
