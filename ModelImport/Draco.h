#import <Foundation/Foundation.h>

@interface ModestDraco : NSObject
- (instancetype)initWithBytes:(const void *)bytes length:(NSUInteger)length
                     vertices:(NSUInteger)vertices budget:(NSUInteger)budget;
@property (readonly) NSUInteger triangles;
- (BOOL)readIndices:(uint32_t *)indices;
- (BOOL)readAttribute:(uint32_t)identifier components:(NSUInteger)components
           normalized:(BOOL)normalized into:(float *)values;
@end
