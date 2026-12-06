// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#ifndef SPUUPDATEAUTH_H
#define SPUUPDATEAUTH_H

#import <Foundation/Foundation.h>

#if defined(BUILDING_SPARKLE_SOURCES_EXTERNALLY)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wquoted-include-in-framework-header"
#import "SUExport.h"
#pragma clang diagnostic pop
#else
#import <Sparkle/SUExport.h>
#endif

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SPUUpdateAuthMode) {
    SPUUpdateAuthModeUpdateStrictlyNewer = 0,
    SPUUpdateAuthModeDirectAcquireGe = 1,
    SPUUpdateAuthModeUpToDateOrRenew = 2,
};

SU_EXPORT extern NSString *const SPUUpdateAuthStatusKey;

SU_EXPORT
@interface SPUUpdateAuth : NSObject

+ (NSUInteger)maxBundleBytes;
+ (NSUInteger)maxOfferBytes;
+ (uint64_t)maxDMGBytes;
+ (BOOL)allowsLoopbackHTTP;

+ (nullable NSString *)activeRootKeyIDHex;
+ (nullable NSString *)hostArchitectureWithError:(NSError * _Nullable * _Nullable)error;
+ (nullable NSString *)productForBundleIdentifier:(NSString *)bundleIdentifier;

+ (nullable NSURL *)canonicalOriginURLFromURL:(NSURL *)url;
+ (BOOL)isApprovedBareURL:(NSURL *)url origin:(NSURL *)origin;
+ (nullable NSString *)relativePathForURL:(NSURL *)url origin:(NSURL *)origin;
+ (BOOL)parseStrictBuildNumber:(NSString *)raw outBuild:(uint64_t *)outBuild;
+ (NSComparisonResult)compareShortVersion:(NSString *)lhsVersion
                                    build:(uint64_t)lhsBuild
                           toShortVersion:(NSString *)rhsVersion
                                    build:(uint64_t)rhsBuild
                                    valid:(BOOL * _Nullable)outValid;

+ (NSString *)defaultSystemStateDirectory;
+ (nullable NSString *)resolveUserStateDirectoryForUserName:(nullable NSString *)userName
                                                expectedUID:(int64_t)expectedUID
                                                     outUID:(nullable uint32_t *)outUID
                                                     outGID:(nullable uint32_t *)outGID
                                                      error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)seedInstalledForProduct:(NSString *)product
                   shortVersion:(NSString *)shortVersion
                          build:(uint64_t)build
             userStateDirectory:(NSString *)userStateDirectory
           systemStateDirectory:(nullable NSString *)systemStateDirectory
                      targetUID:(uint32_t)targetUID
                      targetGID:(uint32_t)targetGID
                          error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)commitTrustBundle:(NSData *)trustData
       userStateDirectory:(NSString *)userStateDirectory
     systemStateDirectory:(nullable NSString *)systemStateDirectory
                targetUID:(uint32_t)targetUID
                targetGID:(uint32_t)targetGID
                  nowUnix:(uint64_t)nowUnix
                    error:(NSError * _Nullable * _Nullable)error;

+ (nullable NSString *)evaluateOffer:(NSData *)offerData
                             product:(NSString *)product
                 appcastShortVersion:(NSString *)appcastShortVersion
                        appcastBuild:(uint64_t)appcastBuild
               enclosureRelativePath:(NSString *)enclosureRelativePath
                      expectedLength:(uint64_t)expectedLength
               installedShortVersion:(nullable NSString *)installedShortVersion
                      installedBuild:(uint64_t)installedBuild
                                mode:(SPUUpdateAuthMode)mode
                      persistOnMatch:(BOOL)persistOnMatch
                  userStateDirectory:(NSString *)userStateDirectory
                systemStateDirectory:(nullable NSString *)systemStateDirectory
                           targetUID:(uint32_t)targetUID
                           targetGID:(uint32_t)targetGID
                             nowUnix:(uint64_t)nowUnix
                               error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)isolateAndVerifyDMGAtPath:(NSString *)sourcePath
                     isolatedPath:(NSString *)isolatedPath
                          product:(NSString *)product
                      trustBundle:(NSData *)trustData
                            offer:(NSData *)offerData
                edSignatureBase64:(NSString *)edSignatureBase64
                edPublicKeyBase64:(NSString *)edPublicKeyBase64
             expectedShortVersion:(NSString *)expectedShortVersion
                    expectedBuild:(uint64_t)expectedBuild
            enclosureRelativePath:(NSString *)enclosureRelativePath
                   expectedLength:(uint64_t)expectedLength
            installedShortVersion:(nullable NSString *)installedShortVersion
                   installedBuild:(uint64_t)installedBuild
                             mode:(SPUUpdateAuthMode)mode
                      persistLane:(BOOL)persistLane
               userStateDirectory:(NSString *)userStateDirectory
             systemStateDirectory:(nullable NSString *)systemStateDirectory
                        targetUID:(uint32_t)targetUID
                        targetGID:(uint32_t)targetGID
                          nowUnix:(uint64_t)nowUnix
                        outHeldFD:(int32_t *)outHeldFD
               outTargetSHA256Hex:(NSString * _Nullable * _Nullable)outTargetSHA256Hex
                outOfferSHA256Hex:(NSString * _Nullable * _Nullable)outOfferSHA256Hex
                            error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)revalidateStagedOffer:(NSData *)stagedOfferData
                      product:(NSString *)product
         expectedShortVersion:(NSString *)expectedShortVersion
                expectedBuild:(uint64_t)expectedBuild
        enclosureRelativePath:(NSString *)enclosureRelativePath
      expectedTargetSHA256Hex:(NSString *)expectedTargetSHA256Hex
               expectedLength:(uint64_t)expectedLength
           userStateDirectory:(NSString *)userStateDirectory
         systemStateDirectory:(nullable NSString *)systemStateDirectory
                      nowUnix:(uint64_t)nowUnix
                        error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)loadStagedArtifactsForProduct:(NSString *)product
                       offerSHA256Hex:(NSString *)offerSHA256Hex
                   userStateDirectory:(NSString *)userStateDirectory
                 systemStateDirectory:(nullable NSString *)systemStateDirectory
                       outTrustBundle:(NSData * _Nullable * _Nullable)outTrustData
                             outOffer:(NSData * _Nullable * _Nullable)outOfferData
                                error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)saveStagedOffer:(NSData *)offerData
         offerSHA256Hex:(NSString *)offerSHA256Hex
     userStateDirectory:(NSString *)userStateDirectory
                  error:(NSError * _Nullable * _Nullable)error;

+ (nullable NSString *)bundleTreeDigestAtPath:(NSString *)bundlePath
                                        error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)fileAtPath:(NSString *)path
         matchesFD:(int32_t)fd
             error:(NSError * _Nullable * _Nullable)error;

+ (nullable NSDictionary<NSString *, id> *)readRawInfoPlistForBundleAtPath:(NSString *)bundlePath
                                                                     error:(NSError * _Nullable * _Nullable)error;

#if !defined(BUILDING_SPARKLE_SOURCES_EXTERNALLY)
+ (void)cancelInstallerConnectionForBundleIdentifier:(NSString *)bundleIdentifier
                                        systemDomain:(BOOL)systemDomain;

+ (void)cancelPreBridgeInstallerAndSweepCachesForBundleIdentifier:(NSString *)bundleIdentifier
                                                       completion:(nullable void (^)(BOOL canceledPreBridge, BOOL livePQAuthorized))completion;

+ (void)probeWaitingInstallerOfferSHA256ForBundleIdentifier:(NSString *)bundleIdentifier
                                                 completion:(void (^)(BOOL running, BOOL pqAuthorized, NSString * _Nullable offerSHA256, BOOL systemDomain))completion;
#endif

@end

NS_ASSUME_NONNULL_END

#endif
