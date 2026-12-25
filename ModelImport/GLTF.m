#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#import <SceneKit/SceneKit.h>
#import <ImageIO/ImageIO.h>
#import "Draco.h"

#define CGLTF_IMPLEMENTATION
#include "../Vendor/cgltf/cgltf.h"

// cgltf owns the parsed graph. Buffer pointers borrow NSData until the scene
// has its own geometry and decoded images. Never let a model open arbitrary URLs.
static NSData *localFile(NSURL *url, NSUInteger limit) {
    int fd = open(url.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return nil;
    @try {
        struct stat st;
        if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size < 0 || (uint64_t)st.st_size > limit) return nil;
        NSMutableData *bytes = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
        for (NSUInteger offset = 0; offset < bytes.length;) {
            ssize_t n = read(fd, (uint8_t *)bytes.mutableBytes + offset, MIN(bytes.length - offset, 1 << 20));
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) return nil;
            offset += n;
        }
        return bytes;
    } @finally {
        close(fd);
    }
}

static NSData *resource(NSURL *directory, const char *uri, NSUInteger limit) {
    if (!uri) return nil;
    NSString *name = [NSString stringWithUTF8String:uri];
    if ([name hasPrefix:@"data:"]) {
        NSRange marker = [name rangeOfString:@";base64,"];
        if (marker.location == NSNotFound) return nil;
        if (name.length - NSMaxRange(marker) > ((limit + 2) / 3) * 4) return nil;
        NSData *bytes = [[NSData alloc] initWithBase64EncodedString:[name substringFromIndex:NSMaxRange(marker)] options:0];
        return bytes.length <= limit ? bytes : nil;
    }
    name = name.stringByRemovingPercentEncoding;
    if (!name.length || name.isAbsolutePath || [name containsString:@":"] || [name.pathComponents containsObject:@".."]) return nil;
    NSURL *file = [directory URLByAppendingPathComponent:name].URLByResolvingSymlinksInPath;
    if (![file.path hasPrefix:[directory.path stringByAppendingString:@"/"]]) return nil;
    return localFile(file, limit);
}

// Check ranges before cgltf_validate walks indices. Cap expanded data as well
// as file bytes: sparse attributes can describe many vertices with little input.
static BOOL validBuffers(cgltf_data *data) {
    for (size_t i = 0; i < data->buffer_views_count; ++i) {
        cgltf_buffer_view *v = &data->buffer_views[i];
        if (!v->buffer || v->offset > v->buffer->size || v->size > v->buffer->size - v->offset) return NO;
    }
    for (size_t i = 0; i < data->accessors_count; ++i) {
        cgltf_accessor *a = &data->accessors[i];
        size_t width = cgltf_calc_size(a->type, a->component_type);
        if (!width || !a->count || a->count > 32000000 || a->stride < width || a->stride > 252) return NO;
        if (a->buffer_view && (a->offset > a->buffer_view->size ||
            (a->count - 1) * a->stride + width > a->buffer_view->size - a->offset)) return NO;
        if (a->is_sparse) {
            cgltf_accessor_sparse *s = &a->sparse;
            if (s->count > a->count || a->stride != width || !s->indices_buffer_view || !s->values_buffer_view ||
                s->indices_byte_offset > s->indices_buffer_view->size || s->values_byte_offset > s->values_buffer_view->size) return NO;
        }
    }
    return cgltf_validate(data) == cgltf_result_success;
}

static SCNWrapMode wrap(cgltf_wrap_mode mode) {
    if (mode == cgltf_wrap_mode_clamp_to_edge) return SCNWrapModeClamp;
    return mode == cgltf_wrap_mode_mirrored_repeat ? SCNWrapModeMirror : SCNWrapModeRepeat;
}

static NSColor *color(const float *rgb, float alpha) {
    static NSColorSpace *linear;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
        linear = [[NSColorSpace alloc] initWithCGColorSpace:space];
        CGColorSpaceRelease(space);
    });
    CGFloat components[] = {rgb[0], rgb[1], rgb[2], alpha};
    return [NSColor colorWithColorSpace:linear components:components count:4];
}

@interface ModestGLTF : NSObject
- (SCNScene *)scene:(cgltf_data *)data directory:(NSURL *)directory;
@end

@implementation ModestGLTF {
    cgltf_data *_data;
    BOOL _requiresDraco;
    NSURL *_directory;
    NSMutableArray<NSData *> *_buffers;
    NSMutableDictionary<NSValue *, id> *_images;
    NSMutableDictionary<NSValue *, SCNMaterial *> *_materials;
    NSMutableDictionary<NSValue *, SCNGeometry *> *_geometry;
    NSUInteger _remainingBytes;
}

- (id)image:(cgltf_image *)image {
    if (!image) return nil;
    NSValue *key = [NSValue valueWithPointer:image];
    if (_images[key]) return _images[key];
    cgltf_buffer_view *view = image->buffer_view;
    NSData *bytes = view ? [NSData dataWithBytes:cgltf_buffer_view_data(view) length:view->size] : resource(_directory, image->uri, 512u << 20);
    if (!bytes) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)bytes, NULL);
    if (!source) return nil;
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    NSUInteger w = [properties[(id)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    NSUInteger h = [properties[(id)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    if (w && h && w <= 8192 && h <= 8192 && w * h * 4 <= _remainingBytes) {
        id decoded = CFBridgingRelease(CGImageSourceCreateImageAtIndex(source, 0, NULL));
        if (decoded) {
            _remainingBytes -= w * h * 4;
            _images[key] = decoded;
        }
    }
    CFRelease(source);
    return _images[key];
}

- (BOOL)texture:(cgltf_texture_view)view into:(SCNMaterialProperty *)property {
    if (!view.texture) return NO;
    id image = [self image:view.texture->webp_image] ?: [self image:view.texture->image];
    if (!image) return NO;
    property.contents = image;
    property.mappingChannel = view.texcoord == 1 ? 1 : 0;
    cgltf_sampler *sampler = view.texture->sampler;
    property.wrapS = sampler ? wrap(sampler->wrap_s) : SCNWrapModeRepeat;
    property.wrapT = sampler ? wrap(sampler->wrap_t) : SCNWrapModeRepeat;
    if (sampler && sampler->mag_filter == cgltf_filter_type_nearest) property.magnificationFilter = SCNFilterModeNearest;
    return YES;
}

- (SCNMaterial *)material:(cgltf_material *)source {
    NSValue *key = [NSValue valueWithPointer:source];
    if (_materials[key]) return _materials[key];
    SCNMaterial *material = [SCNMaterial material];
    _materials[key] = material;
    if (!source) {
        material.diffuse.contents = NSColor.whiteColor;
        material.lightingModelName = SCNLightingModelLambert;
        return material;
    }
    material.doubleSided = source->double_sided;
    material.lightingModelName = source->unlit ? SCNLightingModelConstant : SCNLightingModelPhysicallyBased;
    cgltf_pbr_metallic_roughness pbr = source->pbr_metallic_roughness;
    float *rgba = pbr.base_color_factor;
    NSColor *base = color(rgba, source->alpha_mode == cgltf_alpha_mode_opaque ? 1 : rgba[3]);
    if ([self texture:pbr.base_color_texture into:material.diffuse]) material.multiply.contents = base;
    else material.diffuse.contents = base;
    if (source->alpha_mode == cgltf_alpha_mode_blend) material.writesToDepthBuffer = NO;
    if (source->alpha_mode == cgltf_alpha_mode_mask) {
        material.shaderModifiers = @{SCNShaderModifierEntryPointSurface:
            [NSString stringWithFormat:@"#pragma body\nif (_surface.diffuse.a < %.8f) discard_fragment();", source->alpha_cutoff]};
    }
    if (source->unlit) return material;
    if ([self texture:pbr.metallic_roughness_texture into:material.metalness]) {
        material.metalness.textureComponents = SCNColorMaskBlue;
        material.metalness.intensity = pbr.metallic_factor;
        [self texture:pbr.metallic_roughness_texture into:material.roughness];
        material.roughness.textureComponents = SCNColorMaskGreen;
        material.roughness.intensity = pbr.roughness_factor;
    } else {
        material.metalness.contents = @(pbr.metallic_factor);
        material.roughness.contents = @(pbr.roughness_factor);
    }
    if ([self texture:source->normal_texture into:material.normal]) material.normal.intensity = source->normal_texture.scale;
    if ([self texture:source->occlusion_texture into:material.ambientOcclusion]) {
        material.ambientOcclusion.textureComponents = SCNColorMaskRed;
        material.ambientOcclusion.intensity = source->occlusion_texture.scale;
    }
    if (![self texture:source->emissive_texture into:material.emission]) material.emission.contents = color(source->emissive_factor, 1);
    return material;
}

static SCNGeometrySource *attribute(NSData *bytes, SCNGeometrySourceSemantic semantic, NSUInteger components) {
    return [SCNGeometrySource geometrySourceWithData:bytes semantic:semantic vectorCount:bytes.length / (components * sizeof(float))
                                   floatComponents:YES componentsPerVector:components bytesPerComponent:sizeof(float)
                                        dataOffset:0 dataStride:components * sizeof(float)];
}

- (NSMutableData *)storage:(NSUInteger)size {
    if (size > _remainingBytes) return nil;
    _remainingBytes -= size;
    return [NSMutableData dataWithLength:size];
}

- (NSData *)unpack:(const cgltf_accessor *)a draco:(ModestDraco *)mesh attribute:(const cgltf_accessor *)encoded {
    size_t components = cgltf_num_components(a->type);
    size_t count = a->count * components;
    NSMutableData *bytes = [self storage:count * sizeof(float)];
    if (!bytes) return nil;
    if (encoded) {
        // cgltf represents Draco's unique IDs as indices into the accessor array.
        uint32_t identifier = (uint32_t)cgltf_accessor_index(_data, encoded);
        if (![mesh readAttribute:identifier components:components normalized:a->normalized into:bytes.mutableBytes]) return nil;
    } else if (cgltf_accessor_unpack_floats(a, bytes.mutableBytes, count) != count) return nil;
    const float *values = bytes.bytes;
    for (size_t i = 0; i < count; ++i) if (!isfinite(values[i])) return nil;
    return bytes;
}

static simd_float3 position(const float *v, uint32_t i) {
    return (simd_float3){v[3*i], v[3*i+1], v[3*i+2]};
}

// A mesh without normals still needs lighting in Materials and Solid.
- (SCNGeometrySource *)normals:(NSData *)positions indices:(NSData *)indices {
    NSMutableData *bytes = [self storage:positions.length];
    if (!bytes) return nil;
    float *normals = bytes.mutableBytes;
    const uint32_t *p = indices.bytes;
    for (NSUInteger i = 0; i < indices.length / sizeof(uint32_t); i += 3) {
        simd_float3 a = position(positions.bytes, p[i]);
        simd_float3 n = simd_cross(position(positions.bytes, p[i+1]) - a, position(positions.bytes, p[i+2]) - a);
        for (int j = 0; j < 3; ++j) {
            float *dst = normals + p[i+j] * 3;
            dst[0] += n.x; dst[1] += n.y; dst[2] += n.z;
        }
    }
    for (NSUInteger i = 0; i < positions.length / (3 * sizeof(float)); ++i) {
        simd_float3 n = position(normals, (uint32_t)i);
        float length = simd_length(n);
        if (length > 0 && isfinite(length)) n /= length;
        else n = (simd_float3){0,0,1};
        normals[3*i] = n.x; normals[3*i+1] = n.y; normals[3*i+2] = n.z;
    }
    return attribute(bytes, SCNGeometrySourceSemanticNormal, 3);
}

- (SCNGeometry *)primitive:(cgltf_primitive *)p {
    NSValue *key = [NSValue valueWithPointer:p];
    if (_geometry[key]) return _geometry[key];
    const cgltf_accessor *vertices = cgltf_find_accessor(p, cgltf_attribute_type_position, 0);
    if (!vertices || vertices->type != cgltf_type_vec3) return nil;
    BOOL strip = p->type == cgltf_primitive_type_triangle_strip;
    BOOL fan = p->type == cgltf_primitive_type_triangle_fan;
    if (!strip && !fan && p->type != cgltf_primitive_type_triangles) return nil;
    NSUInteger count = p->indices ? p->indices->count : vertices->count;
    NSUInteger triangles;
    ModestDraco *mesh = nil;
    if (p->has_draco_mesh_compression) {
        if (fan) return nil;
        cgltf_buffer_view *view = p->draco_mesh_compression.buffer_view;
        mesh = [[ModestDraco alloc] initWithBytes:cgltf_buffer_view_data(view) length:view->size
                                         vertices:vertices->count budget:_remainingBytes];
        if (!mesh && _requiresDraco) return nil;
    }
    // A primitive can mix compressed and ordinary attributes. Look up both
    // lists by semantic and channel, independently of accessor order.
    cgltf_primitive encoded = {0};
    if (mesh) {
        encoded.attributes = p->draco_mesh_compression.attributes;
        encoded.attributes_count = p->draco_mesh_compression.attributes_count;
        triangles = mesh.triangles;
        if (!strip && p->indices && count != triangles * 3) return nil;
    } else {
        if (p->indices && !p->indices->buffer_view && !p->indices->is_sparse) return nil;
        if (count < 3 || (!strip && !fan && count % 3)) return nil;
        triangles = strip || fan ? count - 2 : count / 3;
    }
    NSMutableData *indices = [self storage:triangles * 3 * sizeof(uint32_t)];
    if (!indices) return nil;
    uint32_t *dst = indices.mutableBytes;
    if (mesh) {
        if (![mesh readIndices:dst]) return nil;
    } else {
        for (NSUInteger i = 0; i < triangles; ++i) {
            NSUInteger odd = i % 2;
            for (NSUInteger k = 0; k < 3; ++k) {
                NSUInteger index = i * 3 + k;
                if (strip) index = i + (k < 2 ? (k ^ odd) : k);
                if (fan) index = k ? i + k : 0;
                NSUInteger value = p->indices ? cgltf_accessor_read_index(p->indices, index) : index;
                if (value >= vertices->count) return nil;
                *dst++ = (uint32_t)value;
            }
        }
    }

    const cgltf_accessor *positionID = cgltf_find_accessor(&encoded, cgltf_attribute_type_position, 0);
    if (!positionID && !vertices->buffer_view && !vertices->is_sparse) return nil;
    NSData *positions = [self unpack:vertices draco:mesh attribute:positionID];
    if (!positions) return nil;
    NSMutableArray *sources = [NSMutableArray arrayWithObject:attribute(positions, SCNGeometrySourceSemanticVertex, 3)];
    if (!cgltf_find_accessor(p, cgltf_attribute_type_normal, 0)) {
        SCNGeometrySource *normals = [self normals:positions indices:indices];
        if (!normals) return nil;
        [sources addObject:normals];
    }
    const struct {
        cgltf_attribute_type type;
        int channel;
        int components;
        __unsafe_unretained SCNGeometrySourceSemantic semantic;
    } attributes[] = {
        {cgltf_attribute_type_normal, 0, 3, SCNGeometrySourceSemanticNormal},
        {cgltf_attribute_type_tangent, 0, 4, SCNGeometrySourceSemanticTangent},
        {cgltf_attribute_type_color, 0, 4, SCNGeometrySourceSemanticColor},
        {cgltf_attribute_type_texcoord, 0, 2, SCNGeometrySourceSemanticTexcoord},
        {cgltf_attribute_type_texcoord, 1, 2, SCNGeometrySourceSemanticTexcoord},
    };
    for (int i = 0; i < sizeof(attributes) / sizeof(*attributes); ++i) {
        const cgltf_accessor *a = cgltf_find_accessor(p, attributes[i].type, attributes[i].channel);
        if (!a) continue;
        size_t components = cgltf_num_components(a->type);
        if (components != attributes[i].components && !(attributes[i].type == cgltf_attribute_type_color && components == 3)) return nil;
        const cgltf_accessor *identifier = cgltf_find_accessor(&encoded, attributes[i].type, attributes[i].channel);
        NSData *bytes = [self unpack:a draco:mesh attribute:identifier];
        if (!bytes) return nil;
        [sources addObject:attribute(bytes, attributes[i].semantic, components)];
    }
    SCNGeometryElement *element = [SCNGeometryElement geometryElementWithData:indices primitiveType:SCNGeometryPrimitiveTypeTriangles
                                                             primitiveCount:triangles bytesPerIndex:sizeof(uint32_t)];
    SCNGeometry *geometry = [SCNGeometry geometryWithSources:sources elements:@[element]];
    geometry.materials = @[[self material:p->material]];
    _geometry[key] = geometry;
    return geometry;
}

- (BOOL)addNode:(cgltf_node *)source parent:(SCNNode *)parent depth:(NSUInteger)depth {
    if (depth > 128) return NO;
    SCNNode *node = [SCNNode node];
    simd_float4x4 transform;
    cgltf_node_transform_local(source, (float *)&transform);
    for (int i = 0; i < 16; ++i) if (!isfinite(((float *)&transform)[i])) return NO;
    node.simdTransform = transform;
    [parent addChildNode:node];
    if (source->mesh) {
        for (size_t i = 0; i < source->mesh->primitives_count; ++i) {
            SCNGeometry *mesh = [self primitive:&source->mesh->primitives[i]];
            if (!mesh) return NO;
            [node addChildNode:[SCNNode nodeWithGeometry:mesh]];
        }
    }
    for (size_t i = 0; i < source->children_count; ++i) {
        if (![self addNode:source->children[i] parent:node depth:depth + 1]) return NO;
    }
    return YES;
}

- (SCNScene *)scene:(cgltf_data *)data directory:(NSURL *)directory {
    _data = data;
    _directory = directory.URLByResolvingSymlinksInPath;
    _buffers = [NSMutableArray array];
    _images = [NSMutableDictionary dictionary];
    _materials = [NSMutableDictionary dictionary];
    _geometry = [NSMutableDictionary dictionary];
    _remainingBytes = 512u << 20;
    for (size_t i = 0; i < data->extensions_required_count; ++i) {
        const char *name = data->extensions_required[i];
        if (!strcmp(name, "KHR_draco_mesh_compression")) _requiresDraco = YES;
        else if (strcmp(name, "KHR_materials_unlit") && strcmp(name, "KHR_mesh_quantization") &&
                 strcmp(name, "EXT_texture_webp")) return nil;
    }
    for (size_t i = 0; i < data->buffers_count; ++i) {
        cgltf_buffer *buffer = &data->buffers[i];
        if (!buffer->size || buffer->size > _remainingBytes) return nil;
        if (!buffer->uri && i == 0 && data->bin && data->bin_size >= buffer->size) {
            if (data->bin_size > _remainingBytes) return nil;
            _remainingBytes -= data->bin_size;
            buffer->data = (void *)data->bin;
        } else {
            NSData *bytes = resource(_directory, buffer->uri, _remainingBytes);
            if (bytes.length < buffer->size) return nil;
            _remainingBytes -= bytes.length;   // Retain the entire file, even if only a prefix is used.
            [_buffers addObject:bytes];
            buffer->data = (void *)bytes.bytes;
        }
    }
    if (!validBuffers(data)) return nil;
    SCNScene *scene = [SCNScene scene];
    cgltf_scene *active = data->scene ?: (data->scenes_count ? data->scenes : NULL);
    size_t count = active ? active->nodes_count : data->nodes_count;
    for (size_t i = 0; i < count; ++i) {
        cgltf_node *node = active ? active->nodes[i] : &data->nodes[i];
        if (!node->parent && ![self addNode:node parent:scene.rootNode depth:0]) return nil;
    }
    return scene;
}
@end

SCNScene *ModestGLTFScene(NSURL *url, NSURL *directory) {
    NSData * __attribute__((objc_precise_lifetime)) bytes = localFile(url, 512u << 20);
    cgltf_options options = {0};
    cgltf_data *data = NULL;
    if (!bytes.length || cgltf_parse(&options, bytes.bytes, bytes.length, &data) != cgltf_result_success) return nil;
    @try {
        return [[ModestGLTF new] scene:data directory:directory];
    } @finally {
        cgltf_free(data);
    }
}
