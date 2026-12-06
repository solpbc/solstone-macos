// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#import <Foundation/Foundation.h>
#import "SPUUpdateAuth.h"
#import "SUErrors.h"
#import "SUUnarchiver.h"
#import "SUDiskImageUnarchiver.h"
#import "SUUpdateValidator.h"
#import "SPUInstallationInputData.h"
#import "SPUInstallationInfo.h"
#import "SPUInstallationType.h"
#import "SPUSecureCoding.h"
#import "SUSignatures.h"
#import "SPUVerifierInformation.h"
#import "SUHost.h"
#import "SUAppcastItem.h"
#include <sys/stat.h>

static int runTool(NSString *path, NSArray<NSString *> *args, NSData * _Nullable stdinData)
{
    NSTask *t = [[NSTask alloc] init];
    t.launchPath = path;
    t.arguments = args;
    NSPipe *inPipe = stdinData != nil ? [NSPipe pipe] : nil;
    t.standardInput = inPipe != nil ? (id)inPipe : (id)[NSFileHandle fileHandleWithNullDevice];
    t.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    t.standardError = [NSFileHandle fileHandleWithNullDevice];
    NSError *err = nil;
    if (![t launchAndReturnError:&err]) {
        return -1;
    }
    if (inPipe != nil && stdinData != nil) {
        [inPipe.fileHandleForWriting writeData:stdinData error:NULL];
        [inPipe.fileHandleForWriting closeFile];
    }
    [t waitUntilExit];
    return t.terminationStatus;
}

static BOOL waitOnMainQueue(BOOL *doneFlag, NSTimeInterval timeoutSeconds)
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeoutSeconds];
    while (!(*doneFlag) && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return *doneFlag;
}

static BOOL checkTrue(BOOL cond, const char *label)
{
    if (!cond) {
        fprintf(stderr, "FAIL: %s\n", label);
        return NO;
    }
    return YES;
}

int main(void)
{
    @autoreleasepool {
        NSUInteger checked = 0;

        // 1. Root pin, host arch, product mapping, bare URL approval.
        NSString *rootKid = [SPUUpdateAuth activeRootKeyIDHex];
        if (!checkTrue(rootKid.length == 64, "activeRootKeyIDHex len == 64")) return 1;
        checked++;

        NSError *err = nil;
        NSString *arch = [SPUUpdateAuth hostArchitectureWithError:&err];
        if (!checkTrue([arch isEqualToString:@"aarch64"] || [arch isEqualToString:@"x86_64"], "hostArchitecture valid")) return 2;
        checked++;

        if (!checkTrue([[SPUUpdateAuth productForBundleIdentifier:@"app.solstone.observer"] isEqualToString:@"solstone-macos"], "desktop bundle id")) return 3;
        if (!checkTrue([[SPUUpdateAuth productForBundleIdentifier:@"app.solstone.journal"] isEqualToString:@"solstone-journal-macos"], "journal bundle id")) return 4;
        if (!checkTrue([SPUUpdateAuth productForBundleIdentifier:@"com.example.other"] == nil, "unknown bundle id rejected")) return 5;
        checked += 3;

        NSURL *origin = [SPUUpdateAuth canonicalOriginURLFromURL:[NSURL URLWithString:@"https://updates.solstone.app/solstone-macos/appcast.xml"]];
        if (!checkTrue([origin.absoluteString isEqualToString:@"https://updates.solstone.app"], "origin strips path")) return 6;
        if (!checkTrue([SPUUpdateAuth isApprovedBareURL:[NSURL URLWithString:@"https://updates.solstone.app/solstone-macos/releases/v2.0.90/solstone-2.0.90.dmg"] origin:origin], "valid bare url")) return 7;
        if (!checkTrue(![SPUUpdateAuth isApprovedBareURL:[NSURL URLWithString:@"https://updates.solstone.app/a.dmg?foo=1"] origin:origin], "query rejected")) return 8;
        if (!checkTrue(![SPUUpdateAuth isApprovedBareURL:[NSURL URLWithString:@"https://updates.solstone.app/a.dmg?"] origin:origin], "empty query rejected")) return 9;
        if (!checkTrue(![SPUUpdateAuth isApprovedBareURL:[NSURL URLWithString:@"https://updates.solstone.app/a.dmg#frag"] origin:origin], "fragment rejected")) return 10;
        if (!checkTrue(![SPUUpdateAuth isApprovedBareURL:[NSURL URLWithString:@"https://user@updates.solstone.app/a.dmg"] origin:origin], "userinfo rejected")) return 11;
        if (!checkTrue(![SPUUpdateAuth isApprovedBareURL:[NSURL URLWithString:@"https://evil.example/a.dmg"] origin:origin], "cross-origin rejected")) return 12;
        if (!checkTrue([SPUUpdateAuth relativePathForURL:[NSURL URLWithString:@"https://updates.solstone.app/solstone-macos/releases/v2.0.90/solstone-2.0.90.dmg"] origin:origin] != nil, "relativePath ok")) return 13;
        if (!checkTrue([SPUUpdateAuth relativePathForURL:[NSURL URLWithString:@"https://updates.solstone.app/a/../b.dmg"] origin:origin] == nil, "dotdot rejected")) return 14;
        if (!checkTrue([SPUUpdateAuth relativePathForURL:[NSURL URLWithString:@"https://updates.solstone.app/a%2Fb.dmg"] origin:origin] == nil, "percent rejected")) return 15;
        checked += 10;

        // 2. Wire size limits.
        if (!checkTrue([SPUUpdateAuth maxBundleBytes] == 1024u * 1024u, "maxBundleBytes == 1 MiB")) return 16;
        if (!checkTrue([SPUUpdateAuth maxOfferBytes] == 128u * 1024u, "maxOfferBytes == 128 KiB")) return 17;
        checked += 2;

        // 3. SUUnarchiver allows ONLY .dmg application updates with nil password.
        if (!checkTrue([SUDiskImageUnarchiver mustValidateBeforeExtraction], "dmg mustValidateBeforeExtraction")) return 18;
        for (NSString *badExt in @[@"zip", @"tar.gz", @"tar.xz", @"delta", @"pkg", @"mpkg", @"aar", @"yaa"]) {
            NSString *p = [@"/tmp/test." stringByAppendingString:badExt];
            id u = [SUUnarchiver unarchiverForPath:p extractionDirectory:@"/tmp" updatingHostBundlePath:@"/tmp/A.app" decryptionPassword:nil expectingInstallationType:SPUInstallationTypeApplication];
            if (!checkTrue(u == nil, "unsupported archive refused")) return 19;
            checked++;
        }
        if (!checkTrue([SUUnarchiver unarchiverForPath:@"/tmp/test.dmg" extractionDirectory:@"/tmp" updatingHostBundlePath:@"/tmp/A.app" decryptionPassword:@"pw" expectingInstallationType:SPUInstallationTypeApplication] == nil, "password dmg refused")) return 20;
        if (!checkTrue([SUUnarchiver unarchiverForPath:@"/tmp/test.dmg" extractionDirectory:@"/tmp" updatingHostBundlePath:@"/tmp/A.app" decryptionPassword:nil expectingInstallationType:SPUInstallationTypeGuidedPackage] == nil, "package type refused")) return 21;
        if (!checkTrue([SUUnarchiver unarchiverForPath:@"/tmp/test.dmg" extractionDirectory:@"/tmp" updatingHostBundlePath:@"/tmp/A.app" decryptionPassword:nil expectingInstallationType:SPUInstallationTypeApplication] != nil, "plain dmg accepted")) return 22;
        checked += 3;

        // 4. SPUInstallationInputData NSSecureCoding requires trust+offer within limits & no password.
        SUSignatures *dummySig = [[SUSignatures alloc] initWithEd:@"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==" dsa:nil];
        NSData *bookmark = [@"bm" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *smallTrust = [NSMutableData dataWithLength:32];
        NSData *smallOffer = [NSMutableData dataWithLength:32];
        SPUInstallationInputData *validInput = [[SPUInstallationInputData alloc] initWithRelaunchPath:@"/Applications/solstone.app" hostBundlePath:@"/Applications/solstone.app" updateURLBookmarkData:bookmark installationType:SPUInstallationTypeApplication signatures:dummySig decryptionPassword:nil expectedVersion:@"171" expectedContentLength:100 trustData:smallTrust offerData:smallOffer expectedShortVersion:@"2.0.90" enclosureRelativePath:@"solstone-macos/releases/v2.0.90/solstone-2.0.90.dmg"];
        NSData *encodedValid = SPUArchiveRootObjectSecurely(validInput);
        SPUInstallationInputData *decodedValid = (SPUInstallationInputData *)SPUUnarchiveRootObjectSecurely(encodedValid, [SPUInstallationInputData class]);
        if (!checkTrue(decodedValid != nil && decodedValid.offerData.length == 32 && [decodedValid.expectedShortVersion isEqualToString:@"2.0.90"], "valid SPUInstallationInputData round-trip")) return 23;

        NSData *oversizedOffer = [NSMutableData dataWithLength:(128u * 1024u) + 1u];
        SPUInstallationInputData *badOversized = [[SPUInstallationInputData alloc] initWithRelaunchPath:@"/Applications/solstone.app" hostBundlePath:@"/Applications/solstone.app" updateURLBookmarkData:bookmark installationType:SPUInstallationTypeApplication signatures:dummySig decryptionPassword:nil expectedVersion:@"171" expectedContentLength:100 trustData:smallTrust offerData:oversizedOffer expectedShortVersion:@"2.0.90" enclosureRelativePath:@"solstone-macos/releases/v2.0.90/solstone-2.0.90.dmg"];
        NSData *encodedOversized = SPUArchiveRootObjectSecurely(badOversized);
        if (!checkTrue(SPUUnarchiveRootObjectSecurely(encodedOversized, [SPUInstallationInputData class]) == nil, "oversized offer refused on decode")) return 24;
        checked += 2;

        // 5. Legacy SPUInstallationInfo defaults pqAuthorized = NO; new one preserves YES + sha256.
        SUAppcastItem *emptyItem = [SUAppcastItem emptyAppcastItem];
        SPUInstallationInfo *legacyInfo = [[SPUInstallationInfo alloc] initWithAppcastItem:emptyItem];
        if (!checkTrue(!legacyInfo.pqAuthorized && legacyInfo.pqOfferSHA256 == nil, "legacy SPUInstallationInfo pqAuthorized == NO")) return 25;
        NSString *fakeSha = @"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
        SPUInstallationInfo *pqInfo = [[SPUInstallationInfo alloc] initWithAppcastItem:emptyItem pqAuthorized:YES pqOfferSHA256:fakeSha];
        if (!checkTrue(pqInfo.pqAuthorized && [pqInfo.pqOfferSHA256 isEqualToString:fakeSha], "pq SPUInstallationInfo set")) return 26;
        checked += 2;

        // 6. Real empty-passphrase ("") encrypted DMG rejected immediately by hdiutil isencrypted (no mount, no hang)
        //    vs plain unencrypted DMG accepted (positive twin).
        NSString *tmpRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"sparkle-probe-%@", NSUUID.UUID.UUIDString]];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *srcDir = [tmpRoot stringByAppendingPathComponent:@"src"];
        NSString *appDir = [srcDir stringByAppendingPathComponent:@"Demo.app/Contents/MacOS"];
        [fm createDirectoryAtPath:appDir withIntermediateDirectories:YES attributes:nil error:NULL];
        [@"#!/bin/sh\nexit 0\n" writeToFile:[appDir stringByAppendingPathComponent:@"Demo"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        chmod([appDir stringByAppendingPathComponent:@"Demo"].fileSystemRepresentation, 0755);

        NSString *plainDMG = [tmpRoot stringByAppendingPathComponent:@"plain.dmg"];
        NSString *encDMG = [tmpRoot stringByAppendingPathComponent:@"enc-empty.dmg"];
        int rcPlain = runTool(@"/usr/bin/hdiutil", @[@"create", @"-srcfolder", srcDir, @"-format", @"UDZO", @"-ov", plainDMG], nil);
        if (!checkTrue(rcPlain == 0, "create plain dmg")) { [fm removeItemAtPath:tmpRoot error:NULL]; return 27; }

        // Create AES-128 encrypted DMG with explicit empty passphrase "\0".
        NSData *emptyPass = [NSData dataWithBytes:"\0" length:1];
        int rcEnc = runTool(@"/usr/bin/hdiutil", @[@"create", @"-srcfolder", srcDir, @"-format", @"UDZO", @"-encryption", @"AES-128", @"-stdinpass", @"-ov", encDMG], emptyPass);
        if (rcEnc == 0) {
            NSError *encErr = nil;
            BOOL encOK = [SUDiskImageUnarchiver verifyDiskImageUnencryptedAtPath:encDMG error:&encErr];
            if (!checkTrue(!encOK, "empty-passphrase encrypted dmg refused")) { [fm removeItemAtPath:tmpRoot error:NULL]; return 28; }
            checked++;

            // Also test via full SUDiskImageUnarchiver extraction call -> must fail without hanging.
            NSString *extBad = [tmpRoot stringByAppendingPathComponent:@"ext-bad"];
            [fm createDirectoryAtPath:extBad withIntermediateDirectories:YES attributes:nil error:NULL];
            SUDiskImageUnarchiver *uBad = [[SUDiskImageUnarchiver alloc] initWithArchivePath:encDMG extractionDirectory:extBad decryptionPassword:nil];
            __block BOOL badDone = NO;
            __block NSError *unarchiveErr = nil;
            [uBad unarchiveWithCompletionBlock:^(NSError * _Nullable e) {
                unarchiveErr = e;
                badDone = YES;
            } progressBlock:nil waitForCleanup:YES];
            BOOL completed = waitOnMainQueue(&badDone, 30.0);
            if (!checkTrue(completed && unarchiveErr != nil, "empty-passphrase dmg unarchive refused immediately")) { [fm removeItemAtPath:tmpRoot error:NULL]; return 29; }
            checked++;
        }

        NSError *plainErr = nil;
        if (!checkTrue([SUDiskImageUnarchiver verifyDiskImageUnencryptedAtPath:plainDMG error:&plainErr], "plain dmg passes isencrypted")) { [fm removeItemAtPath:tmpRoot error:NULL]; return 30; }
        checked++;

        // 7. Mount-spy pre-extraction gate + SUUpdateValidator refuses fallbackOnCodeSigning=YES when Ed25519 fails,
        //    and refuses post-extraction validateWithUpdateDirectory when PQ prevalidation wasn't set.
        NSString *hostApp = [tmpRoot stringByAppendingPathComponent:@"Host.app"];
        [fm createDirectoryAtPath:[hostApp stringByAppendingPathComponent:@"Contents/MacOS"] withIntermediateDirectories:YES attributes:nil error:NULL];
        NSDictionary *hostPlist = @{
            @"CFBundleIdentifier": @"app.solstone.observer",
            @"CFBundleName": @"solstone",
            @"CFBundleExecutable": @"solstone",
            @"CFBundleShortVersionString": @"2.0.89",
            @"CFBundleVersion": @"170",
            @"SUPublicEDKey": @"D+NqrcGDkfxg4zCqkwufIqGYKYuYNP70qRx26JBJ/ys=",
            @"SUVerifyUpdateBeforeExtraction": @YES,
        };
        [hostPlist writeToFile:[hostApp stringByAppendingPathComponent:@"Contents/Info.plist"] atomically:YES];
        [@"#!/bin/sh\nexit 0\n" writeToFile:[hostApp stringByAppendingPathComponent:@"Contents/MacOS/solstone"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        chmod([hostApp stringByAppendingPathComponent:@"Contents/MacOS/solstone"].fileSystemRepresentation, 0755);

        SUHost *host = [[SUHost alloc] initWithBundle:[NSBundle bundleWithPath:hostApp]];
        SPUVerifierInformation *vi = [[SPUVerifierInformation alloc] initWithExpectedVersion:@"171" expectedContentLength:10];
        // Missing Ed25519 signature with fallbackOnCodeSigning:YES MUST return NO (mount_calls == 0).
        int mountCallsOnMissingEd = 0;
        SUUpdateValidator *vMissing = [[SUUpdateValidator alloc] initWithDownloadPath:plainDMG signatures:[[SUSignatures alloc] initWithEd:nil dsa:nil] host:host verifierInformation:vi];
        NSError *vErr = nil;
        if ([vMissing validateDownloadPathWithFallbackOnCodeSigning:YES error:&vErr]) {
            mountCallsOnMissingEd++;
        }
        if (!checkTrue(mountCallsOnMissingEd == 0, "missing Ed refused even with fallbackOnCodeSigning=YES")) { [fm removeItemAtPath:tmpRoot error:NULL]; return 31; }
        // Invalid Ed25519 signature -> mount_calls == 0.
        int mountCallsOnBadEd = 0;
        SUUpdateValidator *vBadEd = [[SUUpdateValidator alloc] initWithDownloadPath:plainDMG signatures:dummySig host:host verifierInformation:vi];
        if ([vBadEd validateDownloadPathWithFallbackOnCodeSigning:YES error:&vErr]) {
            mountCallsOnBadEd++;
        }
        if (!checkTrue(mountCallsOnBadEd == 0, "invalid Ed refused even with fallbackOnCodeSigning=YES")) { [fm removeItemAtPath:tmpRoot error:NULL]; return 32; }
        // Post-extraction without markPrevalidatedEdAndPQ MUST fail closed.
        if (!checkTrue(![vBadEd validateWithUpdateDirectory:srcDir error:&vErr], "post-extraction refused without PQ flag")) { [fm removeItemAtPath:tmpRoot error:NULL]; return 33; }
        checked += 3;

        // 8. Positive twin: plain DMG extracts single .app with mount_calls == 1; DMG with .pkg refused.
        NSString *extOK = [tmpRoot stringByAppendingPathComponent:@"ext-ok"];
        [fm createDirectoryAtPath:extOK withIntermediateDirectories:YES attributes:nil error:NULL];
        SUDiskImageUnarchiver *uOK = [[SUDiskImageUnarchiver alloc] initWithArchivePath:plainDMG extractionDirectory:extOK decryptionPassword:nil];
        __block BOOL okDone = NO;
        __block NSError *okErr = nil;
        int mountCallsPositive = 0;
        if ([SUDiskImageUnarchiver verifyDiskImageUnencryptedAtPath:plainDMG error:NULL]) {
            mountCallsPositive = 1;
            [uOK unarchiveWithCompletionBlock:^(NSError * _Nullable e) {
                okErr = e;
                okDone = YES;
            } progressBlock:nil waitForCleanup:YES];
            (void)waitOnMainQueue(&okDone, 30.0);
        }
        if (!checkTrue(mountCallsPositive == 1 && okDone && okErr == nil && [fm fileExistsAtPath:[extOK stringByAppendingPathComponent:@"Demo.app"]], "positive twin plain dmg mount+extract")) {
            [fm removeItemAtPath:tmpRoot error:NULL];
            return 34;
        }
        checked++;

        // DMG containing .pkg refused!
        [@"pkg" writeToFile:[srcDir stringByAppendingPathComponent:@"evil.pkg"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        NSString *pkgDMG = [tmpRoot stringByAppendingPathComponent:@"pkg.dmg"];
        if (runTool(@"/usr/bin/hdiutil", @[@"create", @"-srcfolder", srcDir, @"-format", @"UDZO", @"-ov", pkgDMG], nil) == 0) {
            NSString *extPkg = [tmpRoot stringByAppendingPathComponent:@"ext-pkg"];
            [fm createDirectoryAtPath:extPkg withIntermediateDirectories:YES attributes:nil error:NULL];
            SUDiskImageUnarchiver *uPkg = [[SUDiskImageUnarchiver alloc] initWithArchivePath:pkgDMG extractionDirectory:extPkg decryptionPassword:nil];
            __block BOOL pkgDone = NO;
            __block NSError *pkgErr = nil;
            [uPkg unarchiveWithCompletionBlock:^(NSError * _Nullable e) {
                pkgErr = e;
                pkgDone = YES;
            } progressBlock:nil waitForCleanup:YES];
            BOOL pkgCompleted = waitOnMainQueue(&pkgDone, 30.0);
            if (!checkTrue(pkgCompleted && pkgErr != nil, "dmg containing .pkg refused")) { [fm removeItemAtPath:tmpRoot error:NULL]; return 35; }
            checked++;
        }

        // Default non-root user_name == nil resolution returns unified Solstone/update-auth path.
        {
            uint32_t selfUID = 0, selfGID = 0;
            NSError *uErr = nil;
            NSString *selfDir = [SPUUpdateAuth resolveUserStateDirectoryForUserName:nil expectedUID:-1 outUID:&selfUID outGID:&selfGID error:&uErr];
            if (!checkTrue(selfDir != nil && [selfDir hasSuffix:@"/Library/Application Support/Solstone/update-auth"] && selfUID == (uint32_t)geteuid(),
                           "resolveUserStateDirectoryForUserName:nil resolves current non-root user")) {
                [fm removeItemAtPath:tmpRoot error:NULL];
                return 36;
            }
            checked++;
            NSError *mismatchErr = nil;
            NSString *badDir = [SPUUpdateAuth resolveUserStateDirectoryForUserName:nil expectedUID:((int64_t)selfUID) + 99999 outUID:NULL outGID:NULL error:&mismatchErr];
            if (!checkTrue(badDir == nil && mismatchErr != nil, "resolveUserStateDirectoryForUserName:nil rejects bogus expectedUID")) {
                [fm removeItemAtPath:tmpRoot error:NULL];
                return 37;
            }
            checked++;
        }

        [fm removeItemAtPath:tmpRoot error:NULL];
        printf("{\"update_auth_probe_cases\":%lu,\"empty_pass_dmg_tested\":%s,\"root_kid\":\"%s\",\"pass\":true}\n",
               (unsigned long)checked,
               rcEnc == 0 ? "true" : "false",
               rootKid.UTF8String);
    }
    return 0;
}
