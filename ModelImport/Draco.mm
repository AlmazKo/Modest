#import "Draco.h"
#include <draco/compression/decode.h>
#include <draco/compression/point_cloud/point_cloud_decoder.h>
#include <draco/core/varint_decoding.h>
#include <draco/metadata/metadata_decoder.h>

// A tiny buffer can advertise a very large mesh. Check the Draco 2.2 bitstream
// counts before the decoder allocates connectivity tables. The buffer is copied
// by value so decoding still starts at the header.
static bool fits(draco::DecoderBuffer buffer, size_t vertices, size_t budget) {
    draco::DracoHeader header;
    if (!draco::PointCloudDecoder::DecodeHeader(&buffer, &header).ok() ||
        header.encoder_type != draco::TRIANGULAR_MESH ||
        header.version_major != 2 || header.version_minor != 2) return false;
    if (header.flags & METADATA_FLAG_MASK) {
        draco::GeometryMetadata metadata;
        if (!draco::MetadataDecoder().DecodeGeometryMetadata(&buffer, &metadata)) return false;
    }
    uint32_t points, faces;
    if (header.encoder_method == draco::MESH_EDGEBREAKER_ENCODING) {
        uint8_t traversal;
        if (!buffer.Decode(&traversal) || !draco::DecodeVarint(&points, &buffer) ||
            !draco::DecodeVarint(&faces, &buffer)) return false;
    } else if (header.encoder_method == draco::MESH_SEQUENTIAL_ENCODING) {
        if (!draco::DecodeVarint(&faces, &buffer) || !draco::DecodeVarint(&points, &buffer)) return false;
    } else return false;
    // EdgeBreaker may split vertices at attribute seams.
    return points && points <= vertices && faces && (vertices + faces) * 3 * sizeof(float) <= budget;
}

@implementation ModestDraco {
    std::unique_ptr<draco::Mesh> _mesh;
}

- (instancetype)initWithBytes:(const void *)bytes length:(NSUInteger)length
                     vertices:(NSUInteger)vertices budget:(NSUInteger)budget {
    if (!(self = [super init])) return nil;
    try {
        draco::DecoderBuffer buffer;
        buffer.Init(static_cast<const char *>(bytes), length);
        if (!fits(buffer, vertices, budget)) return nil;
        auto decoded = draco::Decoder().DecodeMeshFromBuffer(&buffer);
        if (!decoded.ok()) return nil;
        _mesh = std::move(decoded).value();
        if (!_mesh || _mesh->num_points() != vertices || !_mesh->num_faces()) return nil;
    } catch (const std::exception &) {
        return nil;
    }
    return self;
}

- (NSUInteger)triangles { return _mesh->num_faces(); }

- (BOOL)readIndices:(uint32_t *)indices {
    for (uint32_t i = 0; i < _mesh->num_faces(); ++i) {
        for (auto point : _mesh->face(draco::FaceIndex(i))) {
            if (point.value() >= _mesh->num_points()) return NO;
            *indices++ = point.value();
        }
    }
    return YES;
}

- (BOOL)readAttribute:(uint32_t)identifier components:(NSUInteger)components
           normalized:(BOOL)normalized into:(float *)values {
    int index = _mesh->GetAttributeIdByUniqueId(identifier);
    if (index < 0) return NO;
    auto *attribute = _mesh->attribute(index);
    if (attribute->num_components() != components ||
        (!attribute->is_mapping_identity() && attribute->indices_map_size() != _mesh->num_points())) return NO;
    attribute->set_normalized(normalized);
    for (uint32_t i = 0; i < _mesh->num_points(); ++i) {
        auto entry = attribute->mapped_index(draco::PointIndex(i));
        if (entry.value() >= attribute->size() || !attribute->ConvertValue(entry, components, values)) return NO;
        values += components;
    }
    return YES;
}
@end
