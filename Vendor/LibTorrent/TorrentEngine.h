// Nuvio's own Objective-C front of libtorrent 2.1. GPL-3.0, like Nuvio.
//
// Nothing here waits for libtorrent: which pieces are there and how the swarm does is kept up to
// date from libtorrent's alerts, so every question is answered from memory. Only `stop` waits.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Seen from outside the app too, so that its tests can put an engine of their own in its place.
#define TK_CLASS __attribute__((visibility("default")))

/// A file of the torrent.
TK_CLASS
@interface TKFile : NSObject
@property (nonatomic, readonly) NSInteger index;
@property (nonatomic, readonly, copy) NSString *path;
/// Where the file begins among all the torrent's bytes.
@property (nonatomic, readonly) long long offset;
@property (nonatomic, readonly) long long length;
@end

/// How the download does, at most a second old.
TK_CLASS
@interface TKStats : NSObject
@property (nonatomic, readonly) double downloadRate;
@property (nonatomic, readonly) NSInteger numPeers;
@property (nonatomic, readonly) NSInteger numSeeds;
@property (nonatomic, readonly) double progress;
@property (nonatomic, readonly) long long downloadedBytes;
@end

/// What tells why a torrent doesn't start: whether peers are found, and what happens to them.
TK_CLASS
@interface TKSwarmDiag : NSObject
@property (nonatomic, readonly) NSInteger numPeers;
@property (nonatomic, readonly) NSInteger numSeeds;
@property (nonatomic, readonly) NSInteger numConnections;
@property (nonatomic, readonly) NSInteger connectCandidates;
@property (nonatomic, readonly) NSInteger listPeers;
@property (nonatomic, readonly) NSInteger listSeeds;
@property (nonatomic, readonly, copy) NSString *torrentState;
@property (nonatomic, readonly) long long totalWanted;
@property (nonatomic, readonly) long long totalWantedDone;
@property (nonatomic, readonly) long long allTimeDownload;
@property (nonatomic, readonly) double downloadRate;
@property (nonatomic, readonly) double uploadRate;
@property (nonatomic, readonly) long long outgoingAttempts;
@property (nonatomic, readonly) long long incomingAccepts;
@property (nonatomic, readonly) long long connectFailures;
@property (nonatomic, readonly) NSInteger dhtNodes;
/// How often peers left, by "what was going on/why".
@property (nonatomic, readonly, copy) NSDictionary<NSString *, NSNumber *> *disconnectReasons;
@property (nonatomic, readonly, copy) NSString *lastPeerSource;
@end

/// One torrent. Any thread may call it; the blocks are called on a queue of its own.
TK_CLASS
@interface TorrentEngine : NSObject

- (instancetype)initWithSaveDirectory:(NSString *)saveDirectory
                             maxPeers:(NSInteger)maxPeers
                        extraTrackers:(NSArray<NSString *> *)extraTrackers;

- (void)startMagnet:(NSString *)magnetURI resumeData:(nullable NSData *)resumeData;
/// Asks the trackers and the DHT again at once.
- (void)retryMetadataDiscovery;
/// NO when the magnet can't be read.
@property (nonatomic, readonly) BOOL isActive;

@property (nonatomic, copy, nullable) void (^onMetadata)(void);
/// A piece came and is right. Also called for each piece found on the disk at the start.
@property (nonatomic, copy, nullable) void (^onPieceFinished)(NSInteger pieceIndex);

@property (nonatomic, readonly) BOOL hasMetadata;
- (NSArray<TKFile *> *)files;
@property (nonatomic, readonly) NSInteger pieceLength;
@property (nonatomic, readonly) NSInteger pieceCount;

/// Downloads this file and no other.
- (void)selectFile:(NSInteger)fileIndex;
/// The same, but behind the pieces that are given a priority of their own.
- (void)prepareStreamingForFile:(NSInteger)fileIndex;

- (BOOL)hasPiece:(NSInteger)pieceIndex;
/// The bytes of a piece that is there, else nil.
- (void)readPiece:(NSInteger)pieceIndex completion:(void (^)(NSData * _Nullable))completion NS_SWIFT_DISABLE_ASYNC;
- (void)setPieceDeadline:(NSInteger)pieceIndex milliseconds:(NSInteger)ms;
- (void)clearPieceDeadline:(NSInteger)pieceIndex;
/// 0 = not at all, 1 = last, 7 = first.
- (void)setPiecePriority:(NSInteger)pieceIndex priority:(NSInteger)priority;

/// Bytes a second; 0 = as fast as it goes.
@property (nonatomic) NSInteger downloadLimit;

- (TKStats *)stats;
- (TKSwarmDiag *)diagnostics;

- (void)saveResumeDataWithCompletionHandler:(void (^)(NSData * _Nullable))completionHandler;

- (void)pause;
- (void)resume;
/// Waits until everything is written and the files are closed.
- (void)stop;

@end

NS_ASSUME_NONNULL_END
