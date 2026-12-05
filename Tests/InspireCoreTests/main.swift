import Foundation
import TestKit

// 显式注册全部测试：本机无 XCTest 自动发现，靠这里逐条列出。
let tests: [RegisteredTest] = [
    // LibraryReaderTests
    RegisteredTest("LibraryReaderTests.testReadsRealWorldSchema") {
        try LibraryReaderTests().testReadsRealWorldSchema()
    },
    RegisteredTest("LibraryReaderTests.testSkipsThumbnailAsOriginal") {
        try LibraryReaderTests().testSkipsThumbnailAsOriginal()
    },
    // LibraryMigrationTests（T1）
    RegisteredTest("LibraryMigrationTests.testMigratesFieldsFoldersAndReport") {
        try LibraryMigrationTests().testMigratesFieldsFoldersAndReport()
    },
    RegisteredTest("LibraryMigrationTests.testDuplicateContentSkipped") {
        try LibraryMigrationTests().testDuplicateContentSkipped()
    },
    RegisteredTest("LibraryMigrationTests.testSourceLibraryRemainsUntouched") {
        try LibraryMigrationTests().testSourceLibraryRemainsUntouched()
    },
    RegisteredTest("LibraryMigrationTests.testMissingOriginalRecordedAsFailed") {
        try LibraryMigrationTests().testMissingOriginalRecordedAsFailed()
    },
    RegisteredTest("LibraryMigrationTests.testTargetInsideSourceRejected") {
        try LibraryMigrationTests().testTargetInsideSourceRejected()
    },
    RegisteredTest("LibraryMigrationTests.testTargetInsideSymlinkedSourceRejected") {
        try LibraryMigrationTests().testTargetInsideSymlinkedSourceRejected()
    },
    RegisteredTest("LibraryMigrationTests.testTargetInsideSourceCaseInsensitiveRejected") {
        try LibraryMigrationTests().testTargetInsideSourceCaseInsensitiveRejected()
    },
    // LibraryPackTests（T2）
    RegisteredTest("LibraryPackTests.testLibraryLayoutPackImportsViaMigrationCore") {
        try LibraryPackTests().testLibraryLayoutPackImportsViaMigrationCore()
    },
    RegisteredTest("LibraryPackTests.testFlatManifestPackMapsTagsAndFolders") {
        try LibraryPackTests().testFlatManifestPackMapsTagsAndFolders()
    },
    RegisteredTest("LibraryPackTests.testUnrecognizedPackDegradesToPlainImport") {
        try LibraryPackTests().testUnrecognizedPackDegradesToPlainImport()
    },
    RegisteredTest("LibraryPackTests.testMissingOrCorruptPackThrowsUnzipFailed") {
        try LibraryPackTests().testMissingOrCorruptPackThrowsUnzipFailed()
    },
    RegisteredTest("LibraryPackTests.testManifestDotDotEscapeRejected") {
        try LibraryPackTests().testManifestDotDotEscapeRejected()
    },
    RegisteredTest("LibraryPackTests.testSymlinkToOutsidePackNotFollowed") {
        try LibraryPackTests().testSymlinkToOutsidePackNotFollowed()
    },
    RegisteredTest("LibraryPackTests.testDegradeSkipsSymlinkEntriesWithWarning") {
        try LibraryPackTests().testDegradeSkipsSymlinkEntriesWithWarning()
    },
    // ImporterTests
    RegisteredTest("ImporterTests.testImportSingleFile") {
        try ImporterTests().testImportSingleFile()
    },
    RegisteredTest("ImporterTests.testDuplicateContentSkipped") {
        try ImporterTests().testDuplicateContentSkipped()
    },
    RegisteredTest("ImporterTests.testFolderImportRecursive") {
        try ImporterTests().testFolderImportRecursive()
    },
    RegisteredTest("ImporterTests.testNonImageImportsMetadataOnly") {
        try ImporterTests().testNonImageImportsMetadataOnly()
    },
    RegisteredTest("ImporterTests.testPasteboardImport") {
        try ImporterTests().testPasteboardImport()
    },
    RegisteredTest("ImporterTests.testPaletteMirroredToMetadataField") {
        try ImporterTests().testPaletteMirroredToMetadataField()
    },
    RegisteredTest("ImporterTests.testIDCollisionDoesNotPollute") {
        try ImporterTests().testIDCollisionDoesNotPollute()
    },
    RegisteredTest("ImporterTests.testReservedJSONSourceNameRenamed") {
        try ImporterTests().testReservedJSONSourceNameRenamed()
    },
    RegisteredTest("ImporterTests.testThumbnailNamedSourceRenamed") {
        try ImporterTests().testThumbnailNamedSourceRenamed()
    },
    RegisteredTest("ImporterTests.testFolderImportContinuesAfterFileFailure") {
        try ImporterTests().testFolderImportContinuesAfterFileFailure()
    },
    RegisteredTest("ImporterTests.testImportCarriesFindItemIDWarnings") {
        try ImporterTests().testImportCarriesFindItemIDWarnings()
    },
    RegisteredTest("ImporterTests.testFolderImportAggregatesWarnings") {
        try ImporterTests().testFolderImportAggregatesWarnings()
    },
    // IndexTests
    RegisteredTest("IndexTests.testRebuildAndFTSQuery") {
        try IndexTests().testRebuildAndFTSQuery()
    },
    RegisteredTest("IndexTests.testPinyinInitialsHit") {
        try IndexTests().testPinyinInitialsHit()
    },
    RegisteredTest("IndexTests.testUpsertAndRemove") {
        try IndexTests().testUpsertAndRemove()
    },
    RegisteredTest("IndexTests.testDeletedFlagIndexed") {
        try IndexTests().testDeletedFlagIndexed()
    },
    RegisteredTest("IndexTests.testImportUpdatesIndexWithoutRebuild") {
        try IndexTests().testImportUpdatesIndexWithoutRebuild()
    },
    RegisteredTest("IndexTests.testPaletteColumnPopulated") {
        try IndexTests().testPaletteColumnPopulated()
    },
    RegisteredTest("IndexTests.testBadQueryOnInvalidFTS") {
        try IndexTests().testBadQueryOnInvalidFTS()
    },
    RegisteredTest("IndexTests.testLikeWildcardsEscaped") {
        try IndexTests().testLikeWildcardsEscaped()
    },
    RegisteredTest("IndexTests.testItemTagsIndexedAndQueried") {
        try IndexTests().testItemTagsIndexedAndQueried()
    },
    RegisteredTest("IndexTests.testItemFoldersIndexedAndQueried") {
        try IndexTests().testItemFoldersIndexedAndQueried()
    },
    // IntegrityTests
    RegisteredTest("IntegrityTests.testHashAnchoredAtImport") {
        try IntegrityTests().testHashAnchoredAtImport()
    },
    RegisteredTest("IntegrityTests.testOriginalNeverTouchedByOperations") {
        try IntegrityTests().testOriginalNeverTouchedByOperations()
    },
    RegisteredTest("IntegrityTests.testCleanLibraryPassesCheck") {
        try IntegrityTests().testCleanLibraryPassesCheck()
    },
    RegisteredTest("IntegrityTests.testTamperedOriginalDetected") {
        try IntegrityTests().testTamperedOriginalDetected()
    },
    RegisteredTest("IntegrityTests.testMissingOriginalDetected") {
        try IntegrityTests().testMissingOriginalDetected()
    },
    RegisteredTest("IntegrityTests.testManifestExport") {
        try IntegrityTests().testManifestExport()
    },
    RegisteredTest("IntegrityTests.testCheckPersistsCleanRecord") {
        try IntegrityTests().testCheckPersistsCleanRecord()
    },
    RegisteredTest("IntegrityTests.testCheckPersistsFailureCounts") {
        try IntegrityTests().testCheckPersistsFailureCounts()
    },
    // LibraryStoreTests
    RegisteredTest("LibraryStoreTests.testCreateAndOpen") {
        try LibraryStoreTests().testCreateAndOpen()
    },
    RegisteredTest("LibraryStoreTests.testItemMetadataRoundTrip15Fields") {
        try LibraryStoreTests().testItemMetadataRoundTrip15Fields()
    },
    RegisteredTest("LibraryStoreTests.testSoftDeleteAndRestore") {
        try LibraryStoreTests().testSoftDeleteAndRestore()
    },
    RegisteredTest("LibraryStoreTests.testDuplicateAddRejected") {
        try LibraryStoreTests().testDuplicateAddRejected()
    },
    RegisteredTest("LibraryStoreTests.testItemIDShape") {
        LibraryStoreTests().testItemIDShape()
    },
    RegisteredTest("LibraryStoreTests.testFindItemIDSkipsCorruptInspire") {
        try LibraryStoreTests().testFindItemIDSkipsCorruptInspire()
    },
    // PaletteTests
    RegisteredTest("PaletteTests.testTwoColorImageSplitsNearFiftyFifty") {
        try PaletteTests().testTwoColorImageSplitsNearFiftyFifty()
    },
    RegisteredTest("PaletteTests.testSolidColorDominates") {
        try PaletteTests().testSolidColorDominates()
    },
    RegisteredTest("PaletteTests.testTenColorCap") {
        try PaletteTests().testTenColorCap()
    },
    RegisteredTest("PaletteTests.testForegroundBackgroundDistinct") {
        try PaletteTests().testForegroundBackgroundDistinct()
    },
    RegisteredTest("PaletteTests.testHexRoundTrip") {
        PaletteTests().testHexRoundTrip()
    },
    // OrganizeServiceTests
    RegisteredTest("OrganizeServiceTests.testFolderCRUDAndJSONRoundTrip") {
        try OrganizeServiceTests().testFolderCRUDAndJSONRoundTrip()
    },
    RegisteredTest("OrganizeServiceTests.testFolderDeleteStripsItemRefs") {
        try OrganizeServiceTests().testFolderDeleteStripsItemRefs()
    },
    RegisteredTest("OrganizeServiceTests.testDeleteFolderAbortOnUnstripableItemKeepsTree") {
        try OrganizeServiceTests().testDeleteFolderAbortOnUnstripableItemKeepsTree()
    },
    RegisteredTest("OrganizeServiceTests.testDeleteFolderIndexFailureRollsBackStrippedRefs") {
        try OrganizeServiceTests().testDeleteFolderIndexFailureRollsBackStrippedRefs()
    },
    RegisteredTest("OrganizeServiceTests.testSetTagsWritesAndSyncsIndex") {
        try OrganizeServiceTests().testSetTagsWritesAndSyncsIndex()
    },
    RegisteredTest("OrganizeServiceTests.testAddRemoveTagsBatchWithUndo") {
        try OrganizeServiceTests().testAddRemoveTagsBatchWithUndo()
    },
    RegisteredTest("OrganizeServiceTests.testSetStarWritesMetadataFieldOnly") {
        try OrganizeServiceTests().testSetStarWritesMetadataFieldOnly()
    },
    RegisteredTest("OrganizeServiceTests.testAnnotationAndFolderMembership") {
        try OrganizeServiceTests().testAnnotationAndFolderMembership()
    },
    RegisteredTest("OrganizeServiceTests.testBatchOperations") {
        try OrganizeServiceTests().testBatchOperations()
    },
    RegisteredTest("OrganizeServiceTests.testBatchFailureRollsBackAtomically") {
        try OrganizeServiceTests().testBatchFailureRollsBackAtomically()
    },
    RegisteredTest("OrganizeServiceTests.testSoftDeleteRestoreAndPurge") {
        try OrganizeServiceTests().testSoftDeleteRestoreAndPurge()
    },
    RegisteredTest("OrganizeServiceTests.testPurgeDropsReferencingUndoCommands") {
        try OrganizeServiceTests().testPurgeDropsReferencingUndoCommands()
    },
    RegisteredTest("OrganizeServiceTests.testPurgeDropsRedoCommands") {
        try OrganizeServiceTests().testPurgeDropsRedoCommands()
    },
    RegisteredTest("OrganizeServiceTests.testPurgeIndexFailureStillDropsCommands") {
        try OrganizeServiceTests().testPurgeIndexFailureStillDropsCommands()
    },
    RegisteredTest("OrganizeServiceTests.testPurgeDirectoryFailureStillDropsCommands") {
        try OrganizeServiceTests().testPurgeDirectoryFailureStillDropsCommands()
    },
    RegisteredTest("OrganizeServiceTests.testUndoRedoJourney") {
        try OrganizeServiceTests().testUndoRedoJourney()
    },
    RegisteredTest("OrganizeServiceTests.testNewOperationClearsRedoAndEmptyUndoNoop") {
        try OrganizeServiceTests().testNewOperationClearsRedoAndEmptyUndoNoop()
    },
    // UI-P0 T2：检查器可编辑标题/链接（写回 metadata + 索引可检索）
    RegisteredTest("OrganizeServiceTests.testSetNameWritesMetadataAndIndexSearchable") {
        try OrganizeServiceTests().testSetNameWritesMetadataAndIndexSearchable()
    },
    RegisteredTest("OrganizeServiceTests.testSetNameRejectsBlankWithoutTouchingStore") {
        try OrganizeServiceTests().testSetNameRejectsBlankWithoutTouchingStore()
    },
    RegisteredTest("OrganizeServiceTests.testSetURLWritesMetadataAndIndexSearchable") {
        try OrganizeServiceTests().testSetURLWritesMetadataAndIndexSearchable()
    },
    // SearchServiceTests
    RegisteredTest("SearchServiceTests.testSearchKeywordsMergesThreePaths") {
        try SearchServiceTests().testSearchKeywordsMergesThreePaths()
    },
    RegisteredTest("SearchServiceTests.testSearchKeywordsDegradesOnBadFTS") {
        try SearchServiceTests().testSearchKeywordsDegradesOnBadFTS()
    },
    RegisteredTest("SearchServiceTests.testSearchByColorOKLabDistanceSorted") {
        try SearchServiceTests().testSearchByColorOKLabDistanceSorted()
    },
    RegisteredTest("SearchServiceTests.testSearchByColorInvalidHexThrows") {
        try SearchServiceTests().testSearchByColorInvalidHexThrows()
    },
    RegisteredTest("SearchServiceTests.testFilterCombinesDimensions") {
        try SearchServiceTests().testFilterCombinesDimensions()
    },
    RegisteredTest("SearchServiceTests.testFilterFolderIncludesDescendants") {
        try SearchServiceTests().testFilterFolderIncludesDescendants()
    },
    RegisteredTest("SearchServiceTests.testQuickSwitchMatchesNameAndPinyin") {
        try SearchServiceTests().testQuickSwitchMatchesNameAndPinyin()
    },
    // PerformanceTests
    RegisteredTest("PerformanceTests.testLoadFilterQuickSwitchUnderBudget") {
        try PerformanceTests().testLoadFilterQuickSwitchUnderBudget()
    },
    RegisteredTest("PerformanceTests.testLoadFilter50kWithinLinearBudget") {
        try PerformanceTests().testLoadFilter50kWithinLinearBudget()
    },
    // ThumbnailSchedulerTests（T4 缩略图管线 S2.3）
    RegisteredTest("ThumbnailSchedulerTests.testCachedLookupNeverTouchesDisk") {
        try ThumbnailSchedulerTests().testCachedLookupNeverTouchesDisk()
    },
    RegisteredTest("ThumbnailSchedulerTests.testCancelDropsPendingCallback") {
        try ThumbnailSchedulerTests().testCancelDropsPendingCallback()
    },
    RegisteredTest("ThumbnailSchedulerTests.testCancelBeforeStartSkipsIOEntirely") {
        try ThumbnailSchedulerTests().testCancelBeforeStartSkipsIOEntirely()
    },
    RegisteredTest("ThumbnailSchedulerTests.testDecodeConcurrencyNeverExceedsTwo") {
        try ThumbnailSchedulerTests().testDecodeConcurrencyNeverExceedsTwo()
    },
    RegisteredTest("ThumbnailSchedulerTests.testPrefetchFillsCacheWithoutCallbacks") {
        try ThumbnailSchedulerTests().testPrefetchFillsCacheWithoutCallbacks()
    },
    RegisteredTest("ThumbnailSchedulerTests.testInvalidateDropsEntryAndReloadsOnNextRequest") {
        try ThumbnailSchedulerTests().testInvalidateDropsEntryAndReloadsOnNextRequest()
    },
    // FolderQueryCacheTests（T4 菜单校验缓存，消 M3 残余 m6）
    RegisteredTest("FolderQueryCacheTests.testSameFolderAndVersionReusesCachedIDs") {
        try FolderQueryCacheTests().testSameFolderAndVersionReusesCachedIDs()
    },
    RegisteredTest("FolderQueryCacheTests.testVersionBumpRecomputes") {
        try FolderQueryCacheTests().testVersionBumpRecomputes()
    },
    RegisteredTest("FolderQueryCacheTests.testDifferentFolderRecomputes") {
        try FolderQueryCacheTests().testDifferentFolderRecomputes()
    },
    RegisteredTest("FolderQueryCacheTests.testInvalidateForcesRecompute") {
        try FolderQueryCacheTests().testInvalidateForcesRecompute()
    },
    // HEICTests（T5 macOS 坑位：缩略图方向/尺寸）
    RegisteredTest("HEICTests.testHeicThumbnailPreservesAspectAndMaxSize") {
        try HEICTests().testHeicThumbnailPreservesAspectAndMaxSize()
    },
    RegisteredTest("HEICTests.testHeicThumbnailAppliesExifOrientation") {
        try HEICTests().testHeicThumbnailAppliesExifOrientation()
    },
    // LibraryVolumeTests（T5 NTFS 检测 / 离线卷）
    RegisteredTest("LibraryVolumeTests.testWindowsFileSystemNamesDetected") {
        LibraryVolumeTests().testWindowsFileSystemNamesDetected()
    },
    RegisteredTest("LibraryVolumeTests.testFileSystemTypeReturnsMountedTypeName") {
        try LibraryVolumeTests().testFileSystemTypeReturnsMountedTypeName()
    },
    RegisteredTest("LibraryVolumeTests.testVolumeOfflineOnlyWhenMountUnderVolumesMissing") {
        LibraryVolumeTests().testVolumeOfflineOnlyWhenMountUnderVolumesMissing()
    },
    RegisteredTest("LibraryVolumeTests.testVolumeOfflineErrorMessageIsExplicit") {
        LibraryVolumeTests().testVolumeOfflineErrorMessageIsExplicit()
    },
    // AIAnalysisTests
    RegisteredTest("AIAnalysisTests.testAnalysisRoundTripPreservesFields") {
        try AIAnalysisTests().testAnalysisRoundTripPreservesFields()
    },
    RegisteredTest("AIAnalysisTests.testPartialJSONDecodesWithDefaults") {
        try AIAnalysisTests().testPartialJSONDecodesWithDefaults()
    },
    RegisteredTest("AIAnalysisTests.testMirrorTagsIncludesObjectsStyleHoliday") {
        try AIAnalysisTests().testMirrorTagsIncludesObjectsStyleHoliday()
    },
    RegisteredTest("AIAnalysisTests.testMirrorTagsExcludesFontsAndNonHoliday") {
        try AIAnalysisTests().testMirrorTagsExcludesFontsAndNonHoliday()
    },
    RegisteredTest("AIAnalysisTests.testMirrorTagsDeduplicatesPreservingOrder") {
        try AIAnalysisTests().testMirrorTagsDeduplicatesPreservingOrder()
    },
    RegisteredTest("AIAnalysisTests.testPersistWritesAIThenMirrorsTagsThenIndex") {
        try AIAnalysisTests().testPersistWritesAIThenMirrorsTagsThenIndex()
    },
    RegisteredTest("AIAnalysisTests.testLegacyJSONValueAIDecodesAsNil") {
        try AIAnalysisTests().testLegacyJSONValueAIDecodesAsNil()
    },
    RegisteredTest("AIAnalysisTests.testInspireMetaRoundTripWithAI") {
        try AIAnalysisTests().testInspireMetaRoundTripWithAI()
    },
    // TaggingServiceTests
    RegisteredTest("TaggingServiceTests.testSerialBatchMarksDoneAndReportsProgress") {
        try await TaggingServiceTests().testSerialBatchMarksDoneAndReportsProgress()
    },
    RegisteredTest("TaggingServiceTests.testMidwayFailureRetriesTwiceThenFails") {
        try await TaggingServiceTests().testMidwayFailureRetriesTwiceThenFails()
    },
    RegisteredTest("TaggingServiceTests.testResumeSkipsDoneAfterRestart") {
        try await TaggingServiceTests().testResumeSkipsDoneAfterRestart()
    },
    RegisteredTest("TaggingServiceTests.testForceRerunReanalyzesDoneItems") {
        try await TaggingServiceTests().testForceRerunReanalyzesDoneItems()
    },
    RegisteredTest("TaggingServiceTests.testNoBackendMarksSkipped") {
        try await TaggingServiceTests().testNoBackendMarksSkipped()
    },
    RegisteredTest("TaggingServiceTests.testPersistMirrorsTagsOnSuccess") {
        try await TaggingServiceTests().testPersistMirrorsTagsOnSuccess()
    },
    RegisteredTest("TaggingServiceTests.testUnknownIDThrowsItemNotFound") {
        try await TaggingServiceTests().testUnknownIDThrowsItemNotFound()
    },
    RegisteredTest("TaggingServiceTests.testInitDefaultMaxBackoffIsProduction30s") {
        try await TaggingServiceTests().testInitDefaultMaxBackoffIsProduction30s()
    },
    RegisteredTest("TaggingServiceTests.testBackoffDelayGrowsExponentiallyCappedAtMax") {
        TaggingServiceTests().testBackoffDelayGrowsExponentiallyCappedAtMax()
    },
    RegisteredTest("TaggingServiceTests.testNotConfiguredBackendMarksSkippedWithoutRetry") {
        try await TaggingServiceTests().testNotConfiguredBackendMarksSkippedWithoutRetry()
    },
    RegisteredTest("TaggingServiceTests.testConcurrentEnqueuesDoNotInterleave") {
        try await TaggingServiceTests().testConcurrentEnqueuesDoNotInterleave()
    },
    RegisteredTest("TaggingServiceTests.testUnknownIDThrowsItemNotFoundWithoutBackend") {
        try await TaggingServiceTests().testUnknownIDThrowsItemNotFoundWithoutBackend()
    },
    RegisteredTest("TaggingServiceTests.testCancelAllStopsBatchBeforeNextItem") {
        try await TaggingServiceTests().testCancelAllStopsBatchBeforeNextItem()
    },
    RegisteredTest("TaggingServiceTests.testCancelDuringAnalyzeSkipsPersistWrite") {
        try await TaggingServiceTests().testCancelDuringAnalyzeSkipsPersistWrite()
    },
    RegisteredTest("TaggingServiceTests.testEmptyAnalysisMarksSkippedWithoutPersistingContent") {
        try await TaggingServiceTests()
            .testEmptyAnalysisMarksSkippedWithoutPersistingContent()
    },
    RegisteredTest("TaggingServiceTests.testPartialContentPersistsDoneWithTags") {
        try await TaggingServiceTests().testPartialContentPersistsDoneWithTags()
    },
    RegisteredTest("TaggingServiceTests.testLocalBatchConcurrencyTwoOverlapsAnalyzes") {
        try await TaggingServiceTests().testLocalBatchConcurrencyTwoOverlapsAnalyzes()
    },
    RegisteredTest("TaggingServiceTests.testApiModeBatchStaysSerial") {
        try await TaggingServiceTests().testApiModeBatchStaysSerial()
    },
    RegisteredTest("TaggingServiceTests.testLocalTaggerWarmupBuildsSessionOnce") {
        try await TaggingServiceTests().testLocalTaggerWarmupBuildsSessionOnce()
    },
    // TaggingReadinessTests（M5 本地优先/API 补缺的可用性判定）
    RegisteredTest("TaggingReadinessTests.testLocalReadyWithoutAPIKeyResolvesLocalReady") {
        TaggingReadinessTests().testLocalReadyWithoutAPIKeyResolvesLocalReady()
    },
    RegisteredTest("TaggingReadinessTests.testLocalReadyWithAPIKeyStaysLocalReady") {
        TaggingReadinessTests().testLocalReadyWithAPIKeyStaysLocalReady()
    },
    RegisteredTest("TaggingReadinessTests.testNoLocalModelWithAPIKeyResolvesAPIReady") {
        TaggingReadinessTests().testNoLocalModelWithAPIKeyResolvesAPIReady()
    },
    RegisteredTest("TaggingReadinessTests.testNeitherBackendResolvesUnavailable") {
        TaggingReadinessTests().testNeitherBackendResolvesUnavailable()
    },
    RegisteredTest("TaggingReadinessTests.testSummaryDistinctPerState") {
        TaggingReadinessTests().testSummaryDistinctPerState()
    },
    // MimoRequestTests
    RegisteredTest("MimoRequestTests.testDefaultBaseURLIsMiMoPlatformEndpoint") {
        MimoRequestTests().testDefaultBaseURLIsMiMoPlatformEndpoint()
    },
    RegisteredTest("MimoRequestTests.testEndpointURLAppendsChatCompletions") {
        try MimoRequestTests().testEndpointURLAppendsChatCompletions()
    },
    RegisteredTest("MimoRequestTests.testEndpointURLEmptyBaseThrows") {
        MimoRequestTests().testEndpointURLEmptyBaseThrows()
    },
    RegisteredTest("MimoRequestTests.testImageDataURLIsBase64") {
        try MimoRequestTests().testImageDataURLIsBase64()
    },
    RegisteredTest("MimoRequestTests.testRequestBodyContainsImageURLAndPrompt") {
        try MimoRequestTests().testRequestBodyContainsImageURLAndPrompt()
    },
    RegisteredTest("MimoRequestTests.testParseAnalysisStripsJSONCodeBlock") {
        try MimoRequestTests().testParseAnalysisStripsJSONCodeBlock()
    },
    RegisteredTest("MimoRequestTests.testParseAnalysisFieldLevelDefaults") {
        try MimoRequestTests().testParseAnalysisFieldLevelDefaults()
    },
    RegisteredTest("MimoRequestTests.testParseAnalysisNonJSONThrowsStructured") {
        MimoRequestTests().testParseAnalysisNonJSONThrowsStructured()
    },
    RegisteredTest("MimoRequestTests.testExtractContentHandlesStringAndParts") {
        try MimoRequestTests().testExtractContentHandlesStringAndParts()
    },
    RegisteredTest("MimoRequestTests.testExtractContentMissingChoicesThrows") {
        MimoRequestTests().testExtractContentMissingChoicesThrows()
    },
    // MimoBackendNetworkTests
    RegisteredTest("MimoBackendNetworkTests.testRequestEncodesURLHeaderBodyAndParsesResponse") {
        try await MimoBackendNetworkTests()
            .testRequestEncodesURLHeaderBodyAndParsesResponse()
    },
    RegisteredTest("MimoBackendNetworkTests.testHTTPErrorSurfacesStatusAndBody") {
        try await MimoBackendNetworkTests().testHTTPErrorSurfacesStatusAndBody()
    },
    RegisteredTest("MimoBackendNetworkTests.testMissingAPIKeyThrowsNotConfigured") {
        try await MimoBackendNetworkTests().testMissingAPIKeyThrowsNotConfigured()
    },
    // KeychainStoreTests
    RegisteredTest("KeychainStoreTests.testInMemoryRoundTripAndDelete") {
        try KeychainStoreTests().testInMemoryRoundTripAndDelete()
    },
    RegisteredTest("KeychainStoreTests.testKeychainIsolationByAccount") {
        try KeychainStoreTests().testKeychainIsolationByAccount()
    },
    // PromptBuilderTests
    RegisteredTest("PromptBuilderTests.testObjectPromptContainsSchemaAndVocabulary") {
        PromptBuilderTests().testObjectPromptContainsSchemaAndVocabulary()
    },
    RegisteredTest("PromptBuilderTests.testStylePromptContainsStyleVocabulary") {
        PromptBuilderTests().testStylePromptContainsStyleVocabulary()
    },
    RegisteredTest("PromptBuilderTests.testHolidayPromptContainsChineseFestivalExamples") {
        PromptBuilderTests().testHolidayPromptContainsChineseFestivalExamples()
    },
    RegisteredTest("PromptBuilderTests.testFontPromptHasNoForbiddenPhrases") {
        PromptBuilderTests().testFontPromptHasNoForbiddenPhrases()
    },
    RegisteredTest("PromptBuilderTests.testFullPromptHasFourDimensionsAndSchema") {
        PromptBuilderTests().testFullPromptHasFourDimensionsAndSchema()
    },
    RegisteredTest("PromptBuilderTests.testFullPromptFontSectionAvoidsForbiddenPhrases") {
        PromptBuilderTests().testFullPromptFontSectionAvoidsForbiddenPhrases()
    },
    RegisteredTest("PromptBuilderTests.testForbiddenPhraseDetectorWorks") {
        PromptBuilderTests().testForbiddenPhraseDetectorWorks()
    },
    // PromptSanitizerTests
    RegisteredTest("PromptSanitizerTests.testSanitizeFontNoteRewritesIdentifyAsSimilar") {
        PromptSanitizerTests().testSanitizeFontNoteRewritesIdentifyAsSimilar()
    },
    RegisteredTest("PromptSanitizerTests.testSanitizeFontNoteFallsBackWhenUnrepairable") {
        PromptSanitizerTests().testSanitizeFontNoteFallsBackWhenUnrepairable()
    },
    RegisteredTest("PromptSanitizerTests.testSanitizeFontNoteKeepsCleanNoteUnchanged") {
        PromptSanitizerTests().testSanitizeFontNoteKeepsCleanNoteUnchanged()
    },
    // ModelBundleManagerTests
    RegisteredTest("ModelBundleManagerTests.testParseArrayManifest") {
        try ModelBundleManagerTests().testParseArrayManifest()
    },
    RegisteredTest("ModelBundleManagerTests.testParseWrappedManifest") {
        try ModelBundleManagerTests().testParseWrappedManifest()
    },
    RegisteredTest("ModelBundleManagerTests.testValidateRejectsMissingLicense") {
        ModelBundleManagerTests().testValidateRejectsMissingLicense()
    },
    RegisteredTest("ModelBundleManagerTests.testValidateRejectsBadSHA256") {
        ModelBundleManagerTests().testValidateRejectsBadSHA256()
    },
    RegisteredTest("ModelBundleManagerTests.testValidateRejectsZeroSize") {
        ModelBundleManagerTests().testValidateRejectsZeroSize()
    },
    RegisteredTest("ModelBundleManagerTests.testValidateRejectsDuplicateIDs") {
        ModelBundleManagerTests().testValidateRejectsDuplicateIDs()
    },
    RegisteredTest("ModelBundleManagerTests.testVerifyNotInstalledWhenFileMissing") {
        try ModelBundleManagerTests().testVerifyNotInstalledWhenFileMissing()
    },
    RegisteredTest("ModelBundleManagerTests.testVerifyOKWhenHashMatches") {
        try ModelBundleManagerTests().testVerifyOKWhenHashMatches()
    },
    RegisteredTest("ModelBundleManagerTests.testVerifyDetectsHashMismatch") {
        try ModelBundleManagerTests().testVerifyDetectsHashMismatch()
    },
    RegisteredTest("ModelBundleManagerTests.testInstallRootConvention") {
        ModelBundleManagerTests().testInstallRootConvention()
    },
    RegisteredTest("ModelBundleManagerTests.testFileURLRejectsDotDotTraversal") {
        ModelBundleManagerTests().testFileURLRejectsDotDotTraversal()
    },
    RegisteredTest("ModelBundleManagerTests.testFileURLAcceptsPathInsideRoot") {
        try ModelBundleManagerTests().testFileURLAcceptsPathInsideRoot()
    },
    RegisteredTest("ModelBundleManagerTests.testRepoModelsJSONSkeletonParses") {
        try ModelBundleManagerTests().testRepoModelsJSONSkeletonParses()
    },
    RegisteredTest("ModelBundleManagerTests.testRepoModelsJSONContainsTaggerEntry") {
        try ModelBundleManagerTests().testRepoModelsJSONContainsTaggerEntry()
    },
    // ModelDownloadTests
    RegisteredTest("ModelDownloadTests.testDownloadGoodHashInstallsFile") {
        try await ModelDownloadTests().testDownloadGoodHashInstallsFile()
    },
    RegisteredTest("ModelDownloadTests.testDownloadBadHashRejectsWithoutResidue") {
        try await ModelDownloadTests().testDownloadBadHashRejectsWithoutResidue()
    },
    RegisteredTest("ModelDownloadTests.testDownloadHTTPErrorRetriesTwiceWithBackoff") {
        try await ModelDownloadTests().testDownloadHTTPErrorRetriesTwiceWithBackoff()
    },
    RegisteredTest("ModelDownloadTests.testDownloadProgressMonotonicOnSuccess") {
        try await ModelDownloadTests().testDownloadProgressMonotonicOnSuccess()
    },
    RegisteredTest("ModelDownloadTests.testDownloadTransportInterruptCleansTempAndRetries") {
        try await ModelDownloadTests()
            .testDownloadTransportInterruptCleansTempAndRetries()
    },
    RegisteredTest("ModelDownloadTests.testDownloadBackoffDelayIsExponential") {
        ModelDownloadTests().testDownloadBackoffDelayIsExponential()
    },
    RegisteredTest("ModelDownloadTests.testResolveURLUsesInjectedBase") {
        try ModelDownloadTests().testResolveURLUsesInjectedBase()
    },
    RegisteredTest("ModelDownloadTests.testDefaultResolveBaseIsMirrorWithOfficialFallback") {
        ModelDownloadTests().testDefaultResolveBaseIsMirrorWithOfficialFallback()
    },
    RegisteredTest("ModelDownloadTests.testDownloadFallsBackToMirrorWhenOfficialFails") {
        try await ModelDownloadTests().testDownloadFallsBackToMirrorWhenOfficialFails()
    },
    RegisteredTest("ModelDownloadTests.testCommitSecondStepFailureKeepsOldInstall") {
        try ModelDownloadTests().testCommitSecondStepFailureKeepsOldInstall()
    },
    // OnnxRuntimeTests
    RegisteredTest("OnnxRuntimeTests.testPreprocessSolidImageNormalizesEveryPixel") {
        try OnnxRuntimeTests().testPreprocessSolidImageNormalizesEveryPixel()
    },
    RegisteredTest("OnnxRuntimeTests.testPreprocessProducesNCHWLayout") {
        try OnnxRuntimeTests().testPreprocessProducesNCHWLayout()
    },
    RegisteredTest("OnnxRuntimeTests.testPreprocessUpscalesByBilinearInterpolation") {
        try OnnxRuntimeTests().testPreprocessUpscalesByBilinearInterpolation()
    },
    RegisteredTest("OnnxRuntimeTests.testPreprocessRejectsMismatchedByteCount") {
        OnnxRuntimeTests().testPreprocessRejectsMismatchedByteCount()
    },
    RegisteredTest("OnnxRuntimeTests.testSoftmaxSumsToOneAndPreservesOrder") {
        OnnxRuntimeTests().testSoftmaxSumsToOneAndPreservesOrder()
    },
    RegisteredTest("OnnxRuntimeTests.testSigmoidMidpointAndSaturation") {
        OnnxRuntimeTests().testSigmoidMidpointAndSaturation()
    },
    RegisteredTest("OnnxRuntimeTests.testSelectAppliesThresholdThenTopKSorted") {
        try OnnxRuntimeTests().testSelectAppliesThresholdThenTopKSorted()
    },
    RegisteredTest("OnnxRuntimeTests.testSelectSoftmaxThresholdFiltersBelow") {
        try OnnxRuntimeTests().testSelectSoftmaxThresholdFiltersBelow()
    },
    RegisteredTest("OnnxRuntimeTests.testSelectRejectsLabelScoreMismatch") {
        OnnxRuntimeTests().testSelectRejectsLabelScoreMismatch()
    },
    RegisteredTest(
        "OnnxRuntimeTests.testOnnxSessionInitThrowsRuntimeUnavailableWithoutDependency"
    ) {
        OnnxRuntimeTests().testOnnxSessionInitThrowsRuntimeUnavailableWithoutDependency()
    },
    RegisteredTest("OnnxRuntimeTests.testOnnxSessionRunThrowsWhenUnavailable") {
        OnnxRuntimeTests().testOnnxSessionRunThrowsWhenUnavailable()
    },
    RegisteredTest("OnnxRuntimeTests.testNchwToNhwcTransposesPlanes") {
        try OnnxRuntimeTests().testNchwToNhwcTransposesPlanes()
    },
    RegisteredTest("OnnxRuntimeTests.testInputLayoutShapes") {
        OnnxRuntimeTests().testInputLayoutShapes()
    },
    // CompositeBackendTests
    RegisteredTest(
        "CompositeBackendTests.testMergePrefersPrimaryDimensionsAndFillsMissingFromFallback"
    ) {
        try await CompositeBackendTests()
            .testMergePrefersPrimaryDimensionsAndFillsMissingFromFallback()
    },
    RegisteredTest("CompositeBackendTests.testPrimaryCompleteSkipsFallback") {
        try await CompositeBackendTests().testPrimaryCompleteSkipsFallback()
    },
    RegisteredTest("CompositeBackendTests.testPrimaryNilBehavesAsPureFallback") {
        try await CompositeBackendTests().testPrimaryNilBehavesAsPureFallback()
    },
    RegisteredTest("CompositeBackendTests.testPrimaryNotInstalledFallsBackToAPI") {
        try await CompositeBackendTests().testPrimaryNotInstalledFallsBackToAPI()
    },
    RegisteredTest("CompositeBackendTests.testPrimaryRuntimeUnavailableFallsBackToAPI") {
        try await CompositeBackendTests().testPrimaryRuntimeUnavailableFallsBackToAPI()
    },
    RegisteredTest("CompositeBackendTests.testNoBackendsThrowsNoBackend") {
        try await CompositeBackendTests().testNoBackendsThrowsNoBackend()
    },
    RegisteredTest("CompositeBackendTests.testLocalTaggerMissingModelThrowsNotInstalled") {
        try await CompositeBackendTests().testLocalTaggerMissingModelThrowsNotInstalled()
    },
    RegisteredTest("CompositeBackendTests.testParseSelectedTagsSkipsHeaderAndKeepsNames") {
        CompositeBackendTests().testParseSelectedTagsSkipsHeaderAndKeepsNames()
    },
    RegisteredTest("CompositeBackendTests.testInstalledBackendNilWhenManifestLacksTaggerEntry") {
        CompositeBackendTests().testInstalledBackendNilWhenManifestLacksTaggerEntry()
    },
    RegisteredTest("CompositeBackendTests.testInstalledBackendBuildsWhenVerifyOK") {
        try CompositeBackendTests().testInstalledBackendBuildsWhenVerifyOK()
    },
    RegisteredTest(
        "CompositeBackendTests.testInspectInstalledDistinguishesLabelsCorruptFromNotInstalled"
    ) {
        try CompositeBackendTests()
            .testInspectInstalledDistinguishesLabelsCorruptFromNotInstalled()
    },
    RegisteredTest("CompositeBackendTests.testLocalTaggerNhwcFeedsJAXLayout") {
        try await CompositeBackendTests().testLocalTaggerNhwcFeedsJAXLayout()
    },
    RegisteredTest("CompositeBackendTests.testLocalTaggerDefaultLayoutStaysNCHW") {
        try await CompositeBackendTests().testLocalTaggerDefaultLayoutStaysNCHW()
    },
    RegisteredTest(
        "CompositeBackendTests.testTaggingServiceSkipsWhenLocalModelNotInstalled"
    ) {
        try await CompositeBackendTests()
            .testTaggingServiceSkipsWhenLocalModelNotInstalled()
    },
    RegisteredTest(
        "CompositeBackendTests.testTaggingServiceCompositeWithMissingModelFallsBackToMock"
    ) {
        try await CompositeBackendTests()
            .testTaggingServiceCompositeWithMissingModelFallsBackToMock()
    },
    RegisteredTest("CompositeBackendTests.testFallbackNotConfiguredSwallowedKeepsPrimaryObjects") {
        try await CompositeBackendTests()
            .testFallbackNotConfiguredSwallowedKeepsPrimaryObjects()
    },
    RegisteredTest("CompositeBackendTests.testNoKeyCompositeTagsDoneWithMirroredTags") {
        try await CompositeBackendTests().testNoKeyCompositeTagsDoneWithMirroredTags()
    },
    // LocalModelSmokeTests（T5 网络依赖冒烟，INSPIRE_SMOKE=1 才真跑）
    RegisteredTest("LocalModelSmokeTests.testDownloadPPDetVerifyAndForward") {
        try await LocalModelSmokeTests().testDownloadPPDetVerifyAndForward()
    },
    RegisteredTest("LocalModelSmokeTests.testOptionalTaggerDownloadIfEnabled") {
        try await LocalModelSmokeTests().testOptionalTaggerDownloadIfEnabled()
    },
    RegisteredTest("LocalModelSmokeTests.testSmokeHashMismatchFailsNotSkipped") {
        try await LocalModelSmokeTests().testSmokeHashMismatchFailsNotSkipped()
    },
    RegisteredTest("LocalModelSmokeTests.testVisionEmbedderRealInference") {
        try await LocalModelSmokeTests().testVisionEmbedderRealInference()
    },
    RegisteredTest("ModelBundleManagerTests.testInstalledFileURLResolvesNestedManifestPath") {
        try ModelBundleManagerTests().testInstalledFileURLResolvesNestedManifestPath()
    },
    RegisteredTest("FilterDimensionsTests.testColorMatchRequiresMinimumShare") {
        try FilterDimensionsTests().testColorMatchRequiresMinimumShare()
    },
    RegisteredTest("FilterDimensionsTests.testColorMatchSortsByShareDescending") {
        try FilterDimensionsTests().testColorMatchSortsByShareDescending()
    },
    RegisteredTest("SearchServiceTests.testSearchKeywordsMatchesTags") {
        try SearchServiceTests().testSearchKeywordsMatchesTags()
    },
    RegisteredTest("SemanticIndexTests.testIndexMissingRecomputesWhenModelFingerprintChanges") {
        try await SemanticIndexTests().testIndexMissingRecomputesWhenModelFingerprintChanges()
    },
    RegisteredTest("DuplicateResolverTests.testValidateRequiresExactlyOneKing") {
        try DuplicateResolverTests().testValidateRequiresExactlyOneKing()
    },
    RegisteredTest("DuplicateResolverTests.testPlanMergesTagsAndKeepsHighestStar") {
        try DuplicateResolverTests().testPlanMergesTagsAndKeepsHighestStar()
    },
    RegisteredTest("DuplicateResolverTests.testPlanInheritsAnnotationOnlyWhenKingEmptyAndReportsConflicts") {
        try DuplicateResolverTests().testPlanInheritsAnnotationOnlyWhenKingEmptyAndReportsConflicts()
    },
    RegisteredTest("DuplicateResolverTests.testIgnoredMembersAreNeitherMergedNorRemoved") {
        try DuplicateResolverTests().testIgnoredMembersAreNeitherMergedNorRemoved()
    },
    RegisteredTest("PaletteExportTests.testRGBParsingNormalizesShorthandAndCase") {
        try PaletteExportTests().testRGBParsingNormalizesShorthandAndCase()
    },
    RegisteredTest("PaletteExportTests.testHexListIsOnePerLineAndNormalized") {
        try PaletteExportTests().testHexListIsOnePerLineAndNormalized()
    },
    RegisteredTest("PaletteExportTests.testCSSUsesNumberedCustomProperties") {
        try PaletteExportTests().testCSSUsesNumberedCustomProperties()
    },
    RegisteredTest("PaletteExportTests.testEmptyPaletteThrows") {
        try PaletteExportTests().testEmptyPaletteThrows()
    },
    RegisteredTest("PaletteExportTests.testASEHeaderAndBlockCount") {
        try PaletteExportTests().testASEHeaderAndBlockCount()
    },
    RegisteredTest("PaletteExportTests.testExportDispatchesByFormat") {
        try PaletteExportTests().testExportDispatchesByFormat()
    },
    RegisteredTest("SearchQueryTests.testConjunctionParsesMultipleDimensions") {
        try SearchQueryTests().testConjunctionParsesMultipleDimensions()
    },
    RegisteredTest("SearchQueryTests.testNegationMapsToExcludeDimensions") {
        try SearchQueryTests().testNegationMapsToExcludeDimensions()
    },
    RegisteredTest("SearchQueryTests.testPipeCreatesAnyOfGroups") {
        try SearchQueryTests().testPipeCreatesAnyOfGroups()
    },
    RegisteredTest("SearchQueryTests.testRangesParse") {
        try SearchQueryTests().testRangesParse()
    },
    RegisteredTest("SearchQueryTests.testColorAndQuotedTag") {
        try SearchQueryTests().testColorAndQuotedTag()
    },
    RegisteredTest("SearchQueryTests.testUnknownKeyAndBadValueThrow") {
        try SearchQueryTests().testUnknownKeyAndBadValueThrow()
    },
    RegisteredTest("SearchQueryTests.testLooksLikeQueryDistinguishesFromKeywords") {
        try SearchQueryTests().testLooksLikeQueryDistinguishesFromKeywords()
    },
    RegisteredTest("FilterDimensionsTests.testAnyOfGroupIntersectsWithMainFilter") {
        try FilterDimensionsTests().testAnyOfGroupIntersectsWithMainFilter()
    },
    RegisteredTest("FilterDimensionsTests.testAnyOfGroupsUnion") {
        try FilterDimensionsTests().testAnyOfGroupsUnion()
    },
    RegisteredTest("FilterDimensionsTests.testNestedAnyOfInsideGroupIsIgnored") {
        try FilterDimensionsTests().testNestedAnyOfInsideGroupIsIgnored()
    },
    RegisteredTest("FilterDimensionsTests.testFilterArchiveWithoutAnyOfDecodes") {
        try FilterDimensionsTests().testFilterArchiveWithoutAnyOfDecodes()
    },
    RegisteredTest("TagVocabularyTests.testKnownTagsMapToChineseDisplayNames") {
        try TagVocabularyTests().testKnownTagsMapToChineseDisplayNames()
    },
    RegisteredTest("TagVocabularyTests.testUnknownTagFallsBackToRawAndIsNeverDropped") {
        try TagVocabularyTests().testUnknownTagFallsBackToRawAndIsNeverDropped()
    },
    RegisteredTest("TagVocabularyTests.testOneEnglishTagExpandsToMultipleChineseTerms") {
        try TagVocabularyTests().testOneEnglishTagExpandsToMultipleChineseTerms()
    },
    RegisteredTest("TagVocabularyTests.testMirroredTagsTranslateLocalEnglishLabels") {
        try TagVocabularyTests().testMirroredTagsTranslateLocalEnglishLabels()
    },
    RegisteredTest("TagVocabularyTests.testMirroredTagsKeepChineseCloudLabelsUntouched") {
        try TagVocabularyTests().testMirroredTagsKeepChineseCloudLabelsUntouched()
    },
    RegisteredTest("SmartAlbumTests.testMoveReordersAlbumsAndPersists") {
        try SmartAlbumTests().testMoveReordersAlbumsAndPersists()
    },
    RegisteredTest("SmartAlbumTests.testMoveUnknownAlbumThrows") {
        try SmartAlbumTests().testMoveUnknownAlbumThrows()
    },
    RegisteredTest("SidebarCountsTests.testTagCountsSkipsDeletedAndSortsByUsage") {
        try SidebarCountsTests().testTagCountsSkipsDeletedAndSortsByUsage()
    },
    RegisteredTest("ModelBundleManagerTests.testInstalledFileURLRejectsUnknownFileName") {
        try ModelBundleManagerTests().testInstalledFileURLRejectsUnknownFileName()
    },
    // LocalTaggerBackendTests（M3 session 缓存 / m3 EXIF 方向）
    RegisteredTest("LocalTaggerBackendTests.testAnalyzeBuildsSessionOncePerInstance") {
        try await LocalTaggerBackendTests().testAnalyzeBuildsSessionOncePerInstance()
    },
    RegisteredTest("LocalTaggerBackendTests.testModelFileChangeRebuildsSession") {
        try await LocalTaggerBackendTests().testModelFileChangeRebuildsSession()
    },
    RegisteredTest("LocalTaggerBackendTests.testLoadRGBAAppliesEXIFOrientation") {
        try LocalTaggerBackendTests().testLoadRGBAAppliesEXIFOrientation()
    },
    // SettingsAndIntegrationTests
    RegisteredTest("SettingsAndIntegrationTests.testAutoTagOnImportDefaultsTrueAndPersists") {
        try SettingsAndIntegrationTests().testAutoTagOnImportDefaultsTrueAndPersists()
    },
    RegisteredTest("SettingsAndIntegrationTests.testBaseURLAndModelPersist") {
        try SettingsAndIntegrationTests().testBaseURLAndModelPersist()
    },
    RegisteredTest("SettingsAndIntegrationTests.testSettingsNeverStoreAPIKey") {
        try SettingsAndIntegrationTests().testSettingsNeverStoreAPIKey()
    },
    RegisteredTest("SettingsAndIntegrationTests.testImportHookFiresOnlyOnImported") {
        try SettingsAndIntegrationTests().testImportHookFiresOnlyOnImported()
    },
    RegisteredTest("SettingsAndIntegrationTests.testAutoTagOffDoesNotEnqueue") {
        try await SettingsAndIntegrationTests().testAutoTagOffDoesNotEnqueue()
    },
    RegisteredTest("SettingsAndIntegrationTests.testAutoTagOnWithoutBackendMarksSkipped") {
        try await SettingsAndIntegrationTests().testAutoTagOnWithoutBackendMarksSkipped()
    },
    RegisteredTest("SettingsAndIntegrationTests.testAutoTagOnWithBackendRunsMock") {
        try await SettingsAndIntegrationTests().testAutoTagOnWithBackendRunsMock()
    },
    RegisteredTest("SettingsAndIntegrationTests.testImporterHookWiresToCoordinator") {
        try await SettingsAndIntegrationTests().testImporterHookWiresToCoordinator()
    },
    RegisteredTest("SettingsAndIntegrationTests.testHandleImportedReturnsWhileBackendStillBlocked") {
        try await SettingsAndIntegrationTests()
            .testHandleImportedReturnsWhileBackendStillBlocked()
    },
    RegisteredTest("SettingsAndIntegrationTests.testManualTagItemsRunsMockBackend") {
        try await SettingsAndIntegrationTests().testManualTagItemsRunsMockBackend()
    },
    RegisteredTest("SettingsAndIntegrationTests.testManualTagAllForceReruns") {
        try await SettingsAndIntegrationTests().testManualTagAllForceReruns()
    },
    RegisteredTest("SettingsAndIntegrationTests.testStrongCoordinatorHookImportOnMarksDone") {
        try await SettingsAndIntegrationTests().testStrongCoordinatorHookImportOnMarksDone()
    },
    RegisteredTest("SettingsAndIntegrationTests.testStrongCoordinatorHookImportOffSkipsEnqueue") {
        try await SettingsAndIntegrationTests().testStrongCoordinatorHookImportOffSkipsEnqueue()
    },
    RegisteredTest("SettingsAndIntegrationTests.testStrongCoordinatorHookImportOnWithoutBackendSkips") {
        try await SettingsAndIntegrationTests()
            .testStrongCoordinatorHookImportOnWithoutBackendSkips()
    },
    RegisteredTest("SettingsAndIntegrationTests.testWiredHookDoesNotFireOnDuplicate") {
        try SettingsAndIntegrationTests().testWiredHookDoesNotFireOnDuplicate()
    },
    // ImportCoordinatorTests
    RegisteredTest("ImportCoordinatorTests.testMixedSourcesCountsImportedDuplicateFailed") {
        try ImportCoordinatorTests().testMixedSourcesCountsImportedDuplicateFailed()
    },
    RegisteredTest("ImportCoordinatorTests.testCategoryAppliesOnlyToNewlyImported") {
        try ImportCoordinatorTests().testCategoryAppliesOnlyToNewlyImported()
    },
    RegisteredTest("ImportCoordinatorTests.testAllDuplicatesLeavesUncategorizedBatchEmpty") {
        try ImportCoordinatorTests().testAllDuplicatesLeavesUncategorizedBatchEmpty()
    },
    RegisteredTest("ImportCoordinatorTests.testEmptySourcesReturnsEmptyReport") {
        try ImportCoordinatorTests().testEmptySourcesReturnsEmptyReport()
    },
    RegisteredTest("ImportCoordinatorTests.testNilCategorySkipsOrganizeButStillImports") {
        try ImportCoordinatorTests().testNilCategorySkipsOrganizeButStillImports()
    },
    RegisteredTest("ImportCoordinatorTests.testFolderOnlyBatchAppliesCategoryToAllChildren") {
        try ImportCoordinatorTests().testFolderOnlyBatchAppliesCategoryToAllChildren()
    },
    RegisteredTest("ImportCoordinatorTests.testInvalidFolderCategoryWarnsButKeepsImports") {
        try ImportCoordinatorTests().testInvalidFolderCategoryWarnsButKeepsImports()
    },
    RegisteredTest("ImportCoordinatorTests.testOnProgressReportsPerItemCounts") {
        try ImportCoordinatorTests().testOnProgressReportsPerItemCounts()
    },
    RegisteredTest("ImportCoordinatorTests.testReportCarriesAppliedCategory") {
        try ImportCoordinatorTests().testReportCarriesAppliedCategory()
    },
    RegisteredTest("ImportCoordinatorTests.testCancelTokenStopsAfterCurrentSource") {
        try ImportCoordinatorTests().testCancelTokenStopsAfterCurrentSource()
    },
    RegisteredTest("ImportCoordinatorTests.testPreCancelledTokenImportsNothing") {
        try ImportCoordinatorTests().testPreCancelledTokenImportsNothing()
    },
    RegisteredTest("ImportCoordinatorTests.testCancelAfterImportSkipsCategoryApplication") {
        try ImportCoordinatorTests().testCancelAfterImportSkipsCategoryApplication()
    },
    // StoreWriteGateTests
    RegisteredTest("StoreWriteGateTests.testNestedWithLockOnSameGateDoesNotDeadlock") {
        StoreWriteGateTests().testNestedWithLockOnSameGateDoesNotDeadlock()
    },
    RegisteredTest("StoreWriteGateTests.testCloseDrainBlocksUntilWriteGateReleased") {
        try StoreWriteGateTests().testCloseDrainBlocksUntilWriteGateReleased()
    },
    RegisteredTest("StoreWriteGateTests.testImportRunBlocksWhileWriteGateHeld") {
        try StoreWriteGateTests().testImportRunBlocksWhileWriteGateHeld()
    },
    RegisteredTest("StoreWriteGateTests.testTaggingWriteBlocksWhileWriteGateHeld") {
        try await StoreWriteGateTests().testTaggingWriteBlocksWhileWriteGateHeld()
    },
    RegisteredTest(
        "StoreWriteGateTests.testConcurrentImportAndTaggingWriteSectionsNeverInterleave"
    ) {
        try await StoreWriteGateTests()
            .testConcurrentImportAndTaggingWriteSectionsNeverInterleave()
    },
    // NavigationHistoryTests（UI-P0 T3 面包屑前进/后退）
    RegisteredTest("NavigationHistoryTests.testFreshHistoryHasNoCurrentOrMoves") {
        NavigationHistoryTests().testFreshHistoryHasNoCurrentOrMoves()
    },
    RegisteredTest("NavigationHistoryTests.testPushSkipsConsecutiveDuplicate") {
        NavigationHistoryTests().testPushSkipsConsecutiveDuplicate()
    },
    RegisteredTest("NavigationHistoryTests.testBackForwardWalksEntriesWithoutLosingThem") {
        NavigationHistoryTests().testBackForwardWalksEntriesWithoutLosingThem()
    },
    RegisteredTest("NavigationHistoryTests.testPushAfterBackTruncatesForwardBranch") {
        NavigationHistoryTests().testPushAfterBackTruncatesForwardBranch()
    },
    // ContextMenuPolicyTests（UI-P0 T1 右键菜单语义）
    RegisteredTest("ContextMenuPolicyTests.testEmptySelectionYieldsNoActions") {
        ContextMenuPolicyTests().testEmptySelectionYieldsNoActions()
    },
    RegisteredTest("ContextMenuPolicyTests.testLibrarySelectionExposesFullActionSet") {
        ContextMenuPolicyTests().testLibrarySelectionExposesFullActionSet()
    },
    RegisteredTest("ContextMenuPolicyTests.testTrashSelectionOnlyRestoresOrPurges") {
        ContextMenuPolicyTests().testTrashSelectionOnlyRestoresOrPurges()
    },
    RegisteredTest("ContextMenuPolicyTests.testStarValuesCoverOneToFivePlusClear") {
        ContextMenuPolicyTests().testStarValuesCoverOneToFivePlusClear()
    },
    RegisteredTest("ContextMenuPolicyTests.testSeparatorBeforeOnlyMarksGroupStarts") {
        ContextMenuPolicyTests().testSeparatorBeforeOnlyMarksGroupStarts()
    },
    RegisteredTest("ContextMenuPolicyTests.testFolderActionsOnlyForFolderRows") {
        ContextMenuPolicyTests().testFolderActionsOnlyForFolderRows()
    },
    // ItemDuplicatorTests（显式副本：与导入 SHA 判重相反的语义）
    RegisteredTest("ItemDuplicatorTests.testDuplicateCopiesFilesAndMetadata") {
        try ItemDuplicatorTests().testDuplicateCopiesFilesAndMetadata()
    },
    RegisteredTest("ItemDuplicatorTests.testDuplicateSameSHAIsAllowed") {
        try ItemDuplicatorTests().testDuplicateSameSHAIsAllowed()
    },
    RegisteredTest("ItemDuplicatorTests.testDuplicateMissingItemThrows") {
        try ItemDuplicatorTests().testDuplicateMissingItemThrows()
    },
    RegisteredTest("ItemDuplicatorTests.testDuplicatePreservesOriginalUntouched") {
        try ItemDuplicatorTests().testDuplicatePreservesOriginalUntouched()
    },
    // ImageExporterTests（批量导出：原件直拷/重编码/同名不覆盖）
    RegisteredTest("ImageExporterTests.testExportPNGProducesDecodableFile") {
        try ImageExporterTests().testExportPNGProducesDecodableFile()
    },
    RegisteredTest("ImageExporterTests.testExportJPEGUsesJPGExtension") {
        try ImageExporterTests().testExportJPEGUsesJPGExtension()
    },
    RegisteredTest("ImageExporterTests.testExportOriginalCopiesBytes") {
        try ImageExporterTests().testExportOriginalCopiesBytes()
    },
    RegisteredTest("ImageExporterTests.testExportRefusesOverwrite") {
        try ImageExporterTests().testExportRefusesOverwrite()
    },
    RegisteredTest("ImageExporterTests.testExportNonImageThrowsDecodeFailed") {
        try ImageExporterTests().testExportNonImageThrowsDecodeFailed()
    },
    RegisteredTest("ImageExporterTests.testExportWebPFollowsSystemSupport") {
        try ImageExporterTests().testExportWebPFollowsSystemSupport()
    },
    // AtomicFileCopyTests（UI-P0 M2 导出覆盖语义）
    RegisteredTest("AtomicFileCopyTests.testReplacingExistingTargetSwapsContent") {
        try AtomicFileCopyTests().testReplacingExistingTargetSwapsContent()
    },
    RegisteredTest("AtomicFileCopyTests.testReplacingLeavesTargetIntactWhenCopyFails") {
        try AtomicFileCopyTests().testReplacingLeavesTargetIntactWhenCopyFails()
    },
    RegisteredTest("AtomicFileCopyTests.testReplacingCreatesTargetWhenAbsent") {
        try AtomicFileCopyTests().testReplacingCreatesTargetWhenAbsent()
    },
    // PluginStoreTests（M6 T2 插件 manifest 解析 + 安装事务 + registry）
    RegisteredTest("PluginStoreTests.testGenericManifestParsesAllFields") {
        try PluginStoreTests().testGenericManifestParsesAllFields()
    },
    RegisteredTest("PluginStoreTests.testGenericManifestFillsDefaults") {
        try PluginStoreTests().testGenericManifestFillsDefaults()
    },
    RegisteredTest("PluginStoreTests.testMissingIDThrowsInvalid") {
        try PluginStoreTests().testMissingIDThrowsInvalid()
    },
    RegisteredTest("PluginStoreTests.testMissingEntryThrowsInvalid") {
        try PluginStoreTests().testMissingEntryThrowsInvalid()
    },
    RegisteredTest("PluginStoreTests.testIDWithDotDotThrowsInvalid") {
        try PluginStoreTests().testIDWithDotDotThrowsInvalid()
    },
    RegisteredTest("PluginStoreTests.testIDWithSlashThrowsInvalid") {
        try PluginStoreTests().testIDWithSlashThrowsInvalid()
    },
    RegisteredTest("PluginStoreTests.testThirdPartyManifestMapsToWindowWithReadOnlyPermission") {
        try PluginStoreTests().testThirdPartyManifestMapsToWindowWithReadOnlyPermission()
    },
    RegisteredTest("PluginStoreTests.testThirdPartyManifestFillsDefaults") {
        try PluginStoreTests().testThirdPartyManifestFillsDefaults()
    },
    RegisteredTest("PluginStoreTests.testInstallGenericPackageRegistersRecord") {
        try PluginStoreTests().testInstallGenericPackageRegistersRecord()
    },
    RegisteredTest("PluginStoreTests.testInstallThirdPartyPackageMapsFields") {
        try PluginStoreTests().testInstallThirdPartyPackageMapsFields()
    },
    RegisteredTest("PluginStoreTests.testUnsupportedPackageExtensionRejected") {
        try PluginStoreTests().testUnsupportedPackageExtensionRejected()
    },
    RegisteredTest("PluginStoreTests.testInstallWithoutReplaceThrowsAlreadyInstalled") {
        try PluginStoreTests().testInstallWithoutReplaceThrowsAlreadyInstalled()
    },
    RegisteredTest("PluginStoreTests.testInstallWithReplaceOverwritesExisting") {
        try PluginStoreTests().testInstallWithReplaceOverwritesExisting()
    },
    RegisteredTest("PluginStoreTests.testSetEnabledPersistsAcrossStoreInstances") {
        try PluginStoreTests().testSetEnabledPersistsAcrossStoreInstances()
    },
    RegisteredTest("PluginStoreTests.testUninstallRemovesDirectoryAndRecord") {
        try PluginStoreTests().testUninstallRemovesDirectoryAndRecord()
    },
    RegisteredTest("PluginStoreTests.testEntryEscapeRejected") {
        try PluginStoreTests().testEntryEscapeRejected()
    },
    RegisteredTest("PluginStoreTests.testSymlinkPackageRejected") {
        try PluginStoreTests().testSymlinkPackageRejected()
    },
    // SidebarCountsTests（v0.1.2 S1.1 / S1.2）
    RegisteredTest("SidebarCountsTests.testCountsSplitSmartViewsAndIgnoreDeleted") {
        try SidebarCountsTests().testCountsSplitSmartViewsAndIgnoreDeleted()
    },
    RegisteredTest("SidebarCountsTests.testFolderCountIncludesDescendantsButNotDeleted") {
        try SidebarCountsTests().testFolderCountIncludesDescendantsButNotDeleted()
    },
    RegisteredTest("SidebarCountsTests.testEmptyFolderCountsAsZeroInsteadOfMissing") {
        try SidebarCountsTests().testEmptyFolderCountsAsZeroInsteadOfMissing()
    },
    RegisteredTest("SidebarCountsTests.testCyclicFolderTreeTerminatesWithoutDoubleCounting") {
        try SidebarCountsTests().testCyclicFolderTreeTerminatesWithoutDoubleCounting()
    },
    RegisteredTest("SidebarCountsTests.testRecentViewCapsAtLimitAndSortsByMtimeDescending") {
        try SidebarCountsTests().testRecentViewCapsAtLimitAndSortsByMtimeDescending()
    },
    // TagGroupTests（v0.1.2 S3 标签体系）
    RegisteredTest("TagGroupTests.testCreateListRenameDeleteGroup") {
        try TagGroupTests().testCreateListRenameDeleteGroup()
    },
    RegisteredTest("TagGroupTests.testGroupIDPrefixedGWithUppercaseAlnumAndUnique") {
        try TagGroupTests().testGroupIDPrefixedGWithUppercaseAlnumAndUnique()
    },
    RegisteredTest("TagGroupTests.testAddAndRemoveTagInGroup") {
        try TagGroupTests().testAddAndRemoveTagInGroup()
    },
    RegisteredTest("TagGroupTests.testGroupsPersistAcrossServiceInstances") {
        try TagGroupTests().testGroupsPersistAcrossServiceInstances()
    },
    RegisteredTest("TagGroupTests.testCorruptTagFileThrowsWithoutClearingIt") {
        try TagGroupTests().testCorruptTagFileThrowsWithoutClearingIt()
    },
    RegisteredTest("TagGroupTests.testRenameTagCountsAffectedItemsAndIsIdempotent") {
        try TagGroupTests().testRenameTagCountsAffectedItemsAndIsIdempotent()
    },
    RegisteredTest("TagGroupTests.testMergeTagDeduplicatesAndCountsAffectedItems") {
        try TagGroupTests().testMergeTagDeduplicatesAndCountsAffectedItems()
    },
    RegisteredTest("TagGroupTests.testDeleteTagRemovesEverywhereAndIsIdempotent") {
        try TagGroupTests().testDeleteTagRemovesEverywhereAndIsIdempotent()
    },
    RegisteredTest("TagGroupTests.testUsageCountsTagsDescending") {
        try TagGroupTests().testUsageCountsTagsDescending()
    },
    // PluginPermissionTests（v0.1.2 S2.1 权限门禁）
    RegisteredTest("PluginPermissionTests.testDeclaredCapabilityIsGranted") {
        PluginPermissionTests().testDeclaredCapabilityIsGranted()
    },
    RegisteredTest("PluginPermissionTests.testUndeclaredCapabilityIsDenied") {
        PluginPermissionTests().testUndeclaredCapabilityIsDenied()
    },
    RegisteredTest("PluginPermissionTests.testLibraryWriteNotImpliedByRead") {
        PluginPermissionTests().testLibraryWriteNotImpliedByRead()
    },
    RegisteredTest("PluginPermissionTests.testComparisonIsCaseInsensitiveAndIgnoresUnknown") {
        PluginPermissionTests().testComparisonIsCaseInsensitiveAndIgnoresUnknown()
    },
    RegisteredTest("PluginPermissionTests.testEmptyPermissionListDeniesEveryCapability") {
        PluginPermissionTests().testEmptyPermissionListDeniesEveryCapability()
    },
    RegisteredTest("PluginPermissionTests.testNotificationRequiresOwnDeclaration") {
        PluginPermissionTests().testNotificationRequiresOwnDeclaration()
    },
    RegisteredTest("PluginPermissionTests.testRawValuesMatchManifestContract") {
        PluginPermissionTests().testRawValuesMatchManifestContract()
    },
    // UntaggedSelectorTests（v0.1.3 S2/S3 未打标选择）
    RegisteredTest("UntaggedSelectorTests.testUntaggedIdsAreSortedByBtimeAscending") {
        UntaggedSelectorTests().testUntaggedIdsAreSortedByBtimeAscending()
    },
    RegisteredTest("UntaggedSelectorTests.testDoneItemsAreSkipped") {
        UntaggedSelectorTests().testDoneItemsAreSkipped()
    },
    RegisteredTest("UntaggedSelectorTests.testDeletedItemsAreExcluded") {
        UntaggedSelectorTests().testDeletedItemsAreExcluded()
    },
    RegisteredTest("UntaggedSelectorTests.testFailedAndSkippedCountAsUntagged") {
        UntaggedSelectorTests().testFailedAndSkippedCountAsUntagged()
    },
    RegisteredTest("UntaggedSelectorTests.testEmptyInputReturnsEmpty") {
        UntaggedSelectorTests().testEmptyInputReturnsEmpty()
    },
    // FilterDimensionsTests（v0.1.5 S1 筛选器补全）
    RegisteredTest("FilterDimensionsTests.testShapeFilterSelectsEachTier") {
        try FilterDimensionsTests().testShapeFilterSelectsEachTier()
    },
    RegisteredTest("FilterDimensionsTests.testShapeFilterSkipsItemsWithoutDimensions") {
        try FilterDimensionsTests().testShapeFilterSkipsItemsWithoutDimensions()
    },
    RegisteredTest("FilterDimensionsTests.testColorFilterHitsPaletteColorAndMissesOtherColor") {
        try FilterDimensionsTests().testColorFilterHitsPaletteColorAndMissesOtherColor()
    },
    RegisteredTest("FilterDimensionsTests.testColorFilterThresholdControlsNearMiss") {
        try FilterDimensionsTests().testColorFilterThresholdControlsNearMiss()
    },
    RegisteredTest("FilterDimensionsTests.testAnnotationContainsMatchesSubstring") {
        try FilterDimensionsTests().testAnnotationContainsMatchesSubstring()
    },
    RegisteredTest("FilterDimensionsTests.testURLContainsMatchesSubstring") {
        try FilterDimensionsTests().testURLContainsMatchesSubstring()
    },
    RegisteredTest("FilterDimensionsTests.testExcludeExtsDropsMatchingExtensions") {
        try FilterDimensionsTests().testExcludeExtsDropsMatchingExtensions()
    },
    RegisteredTest("FilterDimensionsTests.testExcludeTagsDropsItemsHoldingAnyExcludedTag") {
        try FilterDimensionsTests().testExcludeTagsDropsItemsHoldingAnyExcludedTag()
    },
    RegisteredTest("FilterDimensionsTests.testNewDimensionsIntersectWithEachOther") {
        try FilterDimensionsTests().testNewDimensionsIntersectWithEachOther()
    },
    RegisteredTest("FilterDimensionsTests.testLegacyFilterArchiveDecodesWithDefaults") {
        try FilterDimensionsTests().testLegacyFilterArchiveDecodesWithDefaults()
    },
    // DuplicateScannerTests（v0.1.5 S2 重复扫描）
    RegisteredTest("DuplicateScannerTests.testSameImageDifferentSizeHashDistanceWithinThreshold") {
        try DuplicateScannerTests().testSameImageDifferentSizeHashDistanceWithinThreshold()
    },
    RegisteredTest("DuplicateScannerTests.testUnrelatedImagesHashDistanceLarge") {
        try DuplicateScannerTests().testUnrelatedImagesHashDistanceLarge()
    },
    RegisteredTest("DuplicateScannerTests.testHammingBoundaries") {
        try DuplicateScannerTests().testHammingBoundaries()
    },
    RegisteredTest("DuplicateScannerTests.testDecodeFailureThrowsInsteadOfZero") {
        try DuplicateScannerTests().testDecodeFailureThrowsInsteadOfZero()
    },
    RegisteredTest("DuplicateScannerTests.testScanGroupsSameImageAndOrdersByBtime") {
        try DuplicateScannerTests().testScanGroupsSameImageAndOrdersByBtime()
    },
    RegisteredTest("DuplicateScannerTests.testScanOrdersLargerGroupFirst") {
        try DuplicateScannerTests().testScanOrdersLargerGroupFirst()
    },
    RegisteredTest("DuplicateScannerTests.testScanExcludesDeletedItems") {
        try DuplicateScannerTests().testScanExcludesDeletedItems()
    },
    RegisteredTest("DuplicateScannerTests.testScanFallsBackToOriginalWhenThumbnailMissing") {
        try DuplicateScannerTests().testScanFallsBackToOriginalWhenThumbnailMissing()
    },
    RegisteredTest("DuplicateScannerTests.testScanReportsUndecodableThumbnailInsteadOfHidingIt") {
        try DuplicateScannerTests().testScanReportsUndecodableThumbnailInsteadOfHidingIt()
    },
    RegisteredTest("DuplicateScannerTests.testScanPrefersThumbnailOverOriginal") {
        try DuplicateScannerTests().testScanPrefersThumbnailOverOriginal()
    },
    RegisteredTest("DuplicateScannerTests.testScanCancelledThrowsExplicitError") {
        try DuplicateScannerTests().testScanCancelledThrowsExplicitError()
    },
    RegisteredTest("DuplicateScannerTests.testScanThresholdZeroKeepsOnlyIdenticalHash") {
        try DuplicateScannerTests().testScanThresholdZeroKeepsOnlyIdenticalHash()
    },
    // ModelVerifyCacheTests（v0.1.6 启动提速）
    RegisteredTest("ModelVerifyCacheTests.testFirstVerifyWritesCacheEntry") {
        try ModelVerifyCacheTests().testFirstVerifyWritesCacheEntry()
    },
    RegisteredTest("ModelVerifyCacheTests.testSecondVerifyHitsCacheWithoutHashing") {
        try ModelVerifyCacheTests().testSecondVerifyHitsCacheWithoutHashing()
    },
    RegisteredTest("ModelVerifyCacheTests.testVerifyRecomputesAfterMtimeChange") {
        try ModelVerifyCacheTests().testVerifyRecomputesAfterMtimeChange()
    },
    RegisteredTest("ModelVerifyCacheTests.testCorruptCacheFileFallsBackToRealHash") {
        try ModelVerifyCacheTests().testCorruptCacheFileFallsBackToRealHash()
    },
    RegisteredTest("ModelVerifyCacheTests.testUnwritableCacheDoesNotBlockVerify") {
        try ModelVerifyCacheTests().testUnwritableCacheDoesNotBlockVerify()
    },
    RegisteredTest("ModelVerifyCacheTests.testInvalidateCacheEntryForcesRehash") {
        try ModelVerifyCacheTests().testInvalidateCacheEntryForcesRehash()
    },
    RegisteredTest("ModelVerifyCacheTests.testDeletedInstallInvalidatesCachedOk") {
        try ModelVerifyCacheTests().testDeletedInstallInvalidatesCachedOk()
    },
    RegisteredTest("ModelVerifyCacheTests.testManifestPinChangeInvalidatesCache") {
        try ModelVerifyCacheTests().testManifestPinChangeInvalidatesCache()
    },
    // PluginFormatManifestTests（v0.2.1 S1 Format 运行器）
    RegisteredTest("PluginFormatManifestTests.testGenericFormatsNormalizedAndTreatPluginAsFormat") {
        try PluginFormatManifestTests().testGenericFormatsNormalizedAndTreatPluginAsFormat()
    },
    RegisteredTest("PluginFormatManifestTests.testThirdPartyExtensionsMappedToFormats") {
        try PluginFormatManifestTests().testThirdPartyExtensionsMappedToFormats()
    },
    RegisteredTest("PluginFormatManifestTests.testManifestWithoutFormatsDefaultsToEmpty") {
        try PluginFormatManifestTests().testManifestWithoutFormatsDefaultsToEmpty()
    },
    RegisteredTest("PluginFormatManifestTests.testTypeFormatTreatedAsFormatWithoutFormats") {
        try PluginFormatManifestTests().testTypeFormatTreatedAsFormatWithoutFormats()
    },
    RegisteredTest("PluginFormatManifestTests.testManifestDecodedFromLegacyJSONHasEmptyFormats") {
        try PluginFormatManifestTests().testManifestDecodedFromLegacyJSONHasEmptyFormats()
    },
    RegisteredTest("PluginFormatManifestTests.testFormatsRoundTripThroughCodable") {
        try PluginFormatManifestTests().testFormatsRoundTripThroughCodable()
    },
    // PluginRemoteTests（v0.2.1 S3/S4 URL 安装与更新）
    RegisteredTest("PluginRemoteTests.testVersionComparePatchBumpIsNewer") {
        PluginRemoteTests().testVersionComparePatchBumpIsNewer()
    },
    RegisteredTest("PluginRemoteTests.testVersionCompareMinorIsNumericNotLexical") {
        PluginRemoteTests().testVersionCompareMinorIsNumericNotLexical()
    },
    RegisteredTest("PluginRemoteTests.testVersionCompareEqualAndMissingSegmentsAreSame") {
        PluginRemoteTests().testVersionCompareEqualAndMissingSegmentsAreSame()
    },
    RegisteredTest("PluginRemoteTests.testVersionCompareNonNumericSegmentsCompareAsStrings") {
        PluginRemoteTests().testVersionCompareNonNumericSegmentsCompareAsStrings()
    },
    RegisteredTest("PluginRemoteTests.testNonHTTPSURLRejectedWithoutNetworkRequest") {
        try await PluginRemoteTests().testNonHTTPSURLRejectedWithoutNetworkRequest()
    },
    RegisteredTest("PluginRemoteTests.testOversizeDownloadAbortsAndLeavesNoTempFiles") {
        try await PluginRemoteTests().testOversizeDownloadAbortsAndLeavesNoTempFiles()
    },
    RegisteredTest("PluginRemoteTests.testDownloadFailureCleansTempFiles") {
        try await PluginRemoteTests().testDownloadFailureCleansTempFiles()
    },
    RegisteredTest("PluginRemoteTests.testInstallFromURLRecordsSourceURL") {
        try await PluginRemoteTests().testInstallFromURLRecordsSourceURL()
    },
    RegisteredTest("PluginRemoteTests.testRegistryWithoutSourceURLDecodes") {
        try PluginRemoteTests().testRegistryWithoutSourceURLDecodes()
    },
    RegisteredTest("PluginRemoteTests.testCheckUpdateReportsNewerVersionAvailable") {
        try await PluginRemoteTests().testCheckUpdateReportsNewerVersionAvailable()
    },
    RegisteredTest("PluginRemoteTests.testCheckUpdateReportsUpToDate") {
        try await PluginRemoteTests().testCheckUpdateReportsUpToDate()
    },
    RegisteredTest("PluginRemoteTests.testCheckUpdateReportsCannotCheckWithReason") {
        try await PluginRemoteTests().testCheckUpdateReportsCannotCheckWithReason()
    },
    RegisteredTest("PluginRemoteTests.testCheckUpdateWithoutSourceURLReportsLocalInstall") {
        await PluginRemoteTests().testCheckUpdateWithoutSourceURLReportsLocalInstall()
    },
    RegisteredTest("PluginRemoteTests.testUpdateReplacesInstalledPackageAndKeepsSourceURL") {
        try await PluginRemoteTests().testUpdateReplacesInstalledPackageAndKeepsSourceURL()
    },
    // 层级标签（v0.3.0 S1）
    RegisteredTest("TagHierarchyTests.testSetAndClearParentPersistsAcrossInstances") {
        try TagHierarchyTests().testSetAndClearParentPersistsAcrossInstances()
    },
    RegisteredTest("TagHierarchyTests.testSetParentRejectsSelfParentWithoutWritingFile") {
        try TagHierarchyTests().testSetParentRejectsSelfParentWithoutWritingFile()
    },
    RegisteredTest("TagHierarchyTests.testSetParentRejectsIndirectCycleWithoutWritingFile") {
        try TagHierarchyTests().testSetParentRejectsIndirectCycleWithoutWritingFile()
    },
    RegisteredTest("TagHierarchyTests.testDescendantsAndAncestorsWalkMultipleLevels") {
        try TagHierarchyTests().testDescendantsAndAncestorsWalkMultipleLevels()
    },
    RegisteredTest("TagHierarchyTests.testExpandIncludesSelfAndAllDescendants") {
        try TagHierarchyTests().testExpandIncludesSelfAndAllDescendants()
    },
    RegisteredTest("TagHierarchyTests.testOldTagsFileWithoutHierarchyLoadsEmptyHierarchy") {
        try TagHierarchyTests().testOldTagsFileWithoutHierarchyLoadsEmptyHierarchy()
    },
    RegisteredTest("TagHierarchyTests.testRemovingTagPromotesItsChildrenOneLevel") {
        try TagHierarchyTests().testRemovingTagPromotesItsChildrenOneLevel()
    },
    RegisteredTest("TagHierarchyTests.testFilterExpandsSelectedTagToDescendants") {
        try TagHierarchyTests().testFilterExpandsSelectedTagToDescendants()
    },
    RegisteredTest("TagHierarchyTests.testFilterWithoutExpanderKeepsExactTagMatch") {
        try TagHierarchyTests().testFilterWithoutExpanderKeepsExactTagMatch()
    },
    RegisteredTest("TagHierarchyTests.testMaintenanceRenameIgnoresDescendantsEvenWithExpander") {
        try TagHierarchyTests().testMaintenanceRenameIgnoresDescendantsEvenWithExpander()
    },
    // XMP 互操作（v0.3.0 S2）
    RegisteredTest("XMPMetadataTests.testExportThenParseRoundTripsFields") {
        try XMPMetadataTests().testExportThenParseRoundTripsFields()
    },
    RegisteredTest("XMPMetadataTests.testExportEscapesSpecialCharacters") {
        try XMPMetadataTests().testExportEscapesSpecialCharacters()
    },
    RegisteredTest("XMPMetadataTests.testExportOmitsEmptyFields") {
        try XMPMetadataTests().testExportOmitsEmptyFields()
    },
    RegisteredTest("XMPMetadataTests.testExportBuildsHierarchicalPaths") {
        try XMPMetadataTests().testExportBuildsHierarchicalPaths()
    },
    RegisteredTest("XMPMetadataTests.testExportRejectsHierarchyCycle") {
        try XMPMetadataTests().testExportRejectsHierarchyCycle()
    },
    RegisteredTest("XMPMetadataTests.testParseMissingFieldsReturnsEmpty") {
        try XMPMetadataTests().testParseMissingFieldsReturnsEmpty()
    },
    RegisteredTest("XMPMetadataTests.testParseReadsRatingAttributeForm") {
        try XMPMetadataTests().testParseReadsRatingAttributeForm()
    },
    RegisteredTest("XMPMetadataTests.testParseRejectsInvalidXML") {
        try XMPMetadataTests().testParseRejectsInvalidXML()
    },
    RegisteredTest("XMPMetadataTests.testMergeUnionsTagsAndFillsEmptyFields") {
        try XMPMetadataTests().testMergeUnionsTagsAndFillsEmptyFields()
    },
    RegisteredTest("XMPMetadataTests.testMergeKeepsExistingValuesAndCountsConflicts") {
        try XMPMetadataTests().testMergeKeepsExistingValuesAndCountsConflicts()
    },
    // 智能相册（v0.3.0 S3）
    RegisteredTest("SmartAlbumTests.testSaveListRenameDeleteAlbum") {
        try SmartAlbumTests().testSaveListRenameDeleteAlbum()
    },
    RegisteredTest("SmartAlbumTests.testAlbumsPersistAcrossServiceInstancesWithFilterIntact") {
        try SmartAlbumTests().testAlbumsPersistAcrossServiceInstancesWithFilterIntact()
    },
    RegisteredTest("SmartAlbumTests.testCorruptFileThrowsWithoutClearingIt") {
        try SmartAlbumTests().testCorruptFileThrowsWithoutClearingIt()
    },
    RegisteredTest("SmartAlbumTests.testAlbumIDPrefixedAWithUppercaseAlnumAndUnique") {
        try SmartAlbumTests().testAlbumIDPrefixedAWithUppercaseAlnumAndUnique()
    },
    RegisteredTest("SmartAlbumTests.testLegacyFileMissingAlbumsFieldLoadsEmpty") {
        try SmartAlbumTests().testLegacyFileMissingAlbumsFieldLoadsEmpty()
    },
    RegisteredTest("SmartAlbumTests.testAlbumMissingFilterFieldLoadsEmptyFilter") {
        try SmartAlbumTests().testAlbumMissingFilterFieldLoadsEmptyFilter()
    },
    // SemanticIndexTests（v0.3.0 S4.1 以图搜图）
    RegisteredTest("SemanticIndexTests.testEmbedNormalizesVectorToUnitLength") {
        try SemanticIndexTests().testEmbedNormalizesVectorToUnitLength()
    },
    RegisteredTest("SemanticIndexTests.testEmbedThrowsNotInstalledWithoutModelFile") {
        try SemanticIndexTests().testEmbedThrowsNotInstalledWithoutModelFile()
    },
    RegisteredTest("SemanticIndexTests.testUpsertEmbeddingReadsBackSameVector") {
        try SemanticIndexTests().testUpsertEmbeddingReadsBackSameVector()
    },
    RegisteredTest("SemanticIndexTests.testMissingEmbeddingIDsSkipsIndexedAndDedupes") {
        try SemanticIndexTests().testMissingEmbeddingIDsSkipsIndexedAndDedupes()
    },
    RegisteredTest("SemanticIndexTests.testIndexMissingWritesOnlyMissingVectors") {
        try await SemanticIndexTests().testIndexMissingWritesOnlyMissingVectors()
    },
    RegisteredTest("SemanticIndexTests.testIndexMissingCountsItemFailureWithoutAbortingBatch") {
        try await SemanticIndexTests().testIndexMissingCountsItemFailureWithoutAbortingBatch()
    },
    RegisteredTest("SemanticIndexTests.testSimilarExcludesSelfAndSortsByScoreDescending") {
        try SemanticIndexTests().testSimilarExcludesSelfAndSortsByScoreDescending()
    },
    RegisteredTest("SemanticIndexTests.testSimilarAppliesThreshold") {
        try SemanticIndexTests().testSimilarAppliesThreshold()
    },
    RegisteredTest("SemanticIndexTests.testSimilarSkipsMismatchedDimensionVectors") {
        try SemanticIndexTests().testSimilarSkipsMismatchedDimensionVectors()
    },
    RegisteredTest("SemanticIndexTests.testSimilarReportsNotIndexedTarget") {
        try SemanticIndexTests().testSimilarReportsNotIndexedTarget()
    },
]

exit(TestRunner.run(tests))
