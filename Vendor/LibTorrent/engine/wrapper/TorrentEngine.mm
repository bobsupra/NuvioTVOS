// Nuvio's own Objective-C front of libtorrent 2.1. GPL-3.0, like Nuvio.
#import "TorrentEngine.h"

#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/operations.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_stats.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/write_resume_data.hpp>

#include <map>
#include <memory>
#include <mutex>
#include <vector>

@interface TKFile ()
@property (nonatomic) NSInteger index;
@property (nonatomic, copy) NSString *path;
@property (nonatomic) long long offset;
@property (nonatomic) long long length;
@end
@implementation TKFile
@end

@interface TKStats ()
@property (nonatomic) double downloadRate;
@property (nonatomic) NSInteger numPeers;
@property (nonatomic) NSInteger numSeeds;
@property (nonatomic) double progress;
@property (nonatomic) long long downloadedBytes;
@end
@implementation TKStats
@end

@interface TKSwarmDiag ()
@property (nonatomic) NSInteger numPeers;
@property (nonatomic) NSInteger numSeeds;
@property (nonatomic) NSInteger numConnections;
@property (nonatomic) NSInteger connectCandidates;
@property (nonatomic) NSInteger listPeers;
@property (nonatomic) NSInteger listSeeds;
@property (nonatomic, copy) NSString *torrentState;
@property (nonatomic) long long totalWanted;
@property (nonatomic) long long totalWantedDone;
@property (nonatomic) long long allTimeDownload;
@property (nonatomic) double downloadRate;
@property (nonatomic) double uploadRate;
@property (nonatomic) long long outgoingAttempts;
@property (nonatomic) long long incomingAccepts;
@property (nonatomic) long long connectFailures;
@property (nonatomic) NSInteger dhtNodes;
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *disconnectReasons;
@property (nonatomic, copy) NSString *lastPeerSource;
@end
@implementation TKSwarmDiag
@end

static NSString *text(std::string const &s) {
    return [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding] ?: @"";
}

static NSString *name(lt::torrent_status::state_t state) {
    switch (state) {
        case lt::torrent_status::checking_files: return @"checking_files";
        case lt::torrent_status::downloading_metadata: return @"downloading_metadata";
        case lt::torrent_status::downloading: return @"downloading";
        case lt::torrent_status::finished: return @"finished";
        case lt::torrent_status::seeding: return @"seeding";
        case lt::torrent_status::checking_resume_data: return @"checking_resume_data";
        default: return @"unknown";
    }
}

typedef void (^DataBlock)(NSData *_Nullable);

@implementation TorrentEngine {
    std::string _directory;
    std::vector<std::string> _trackers;
    int _maxPeers;
    /// libtorrent's alerts are read here, one after another, and the blocks called.
    dispatch_queue_t _queue;
    dispatch_source_t _clock;

    /// Guards all below. Held for moments only, never while libtorrent is asked for something.
    std::mutex _lock;
    std::unique_ptr<lt::session> _session;
    lt::torrent_handle _torrent;
    std::shared_ptr<lt::torrent_info const> _info;
    std::vector<bool> _has;
    lt::torrent_status _status;
    /// The pieces' own priorities since the file was chosen.
    std::map<int, int> _priorities;
    std::map<int, NSMutableArray<DataBlock> *> _readers;
    NSMutableArray<DataBlock> *_savers;
    NSMutableDictionary<NSString *, NSNumber *> *_reasons;
    NSString *_lastPeerSource;
    long long _attempts, _accepts, _failures;
    NSInteger _dhtNodes, _limit;
}

- (instancetype)initWithSaveDirectory:(NSString *)saveDirectory maxPeers:(NSInteger)maxPeers extraTrackers:(NSArray<NSString *> *)extraTrackers {
    if ((self = [super init])) {
        _directory = saveDirectory.fileSystemRepresentation;
        _maxPeers = (int)MAX(2, maxPeers);
        for (NSString *tracker in extraTrackers) _trackers.push_back(tracker.UTF8String);
        _queue = dispatch_queue_create("nuvio.torrent.alerts", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        _savers = [NSMutableArray array];
        _reasons = [NSMutableDictionary dictionary];
        _lastPeerSource = @"";
    }
    return self;
}

- (void)dealloc { [self stop]; }

// MARK: - Start and end

- (lt::settings_pack)settings {
    using sp = lt::settings_pack;
    sp pack;
    pack.set_int(sp::alert_mask, lt::alert_category::error | lt::alert_category::status | lt::alert_category::storage
        | lt::alert_category::piece_progress | lt::alert_category::connect | lt::alert_category::tracker | lt::alert_category::dht);
    pack.set_int(sp::alert_queue_size, 10'000);
    // A film should start soon: many peers are tried at once, and one that doesn't answer is given up early.
    pack.set_int(sp::connections_limit, _maxPeers);
    pack.set_int(sp::connection_speed, 60);
    pack.set_int(sp::torrent_connect_boost, 60);
    pack.set_int(sp::peer_connect_timeout, 7);
    // Over uTP, a peer that only knows TCP costs three seconds before TCP is tried. Peers may still come over uTP.
    pack.set_bool(sp::enable_outgoing_utp, false);
    pack.set_bool(sp::announce_to_all_trackers, true);
    pack.set_bool(sp::announce_to_all_tiers, true);
    // Else all who have the whole film are sent away whenever nothing is wanted for a moment, and may not come back soon.
    pack.set_bool(sp::close_redundant_connections, false);
    // The first pieces too in the order they were asked for: by default those are picked at random.
    pack.set_int(sp::initial_picker_threshold, 0);
    // What a peer was asked for comes before a skip in the film counts: a second of it, not three.
    pack.set_int(sp::request_queue_time, 1);
    pack.set_int(sp::stop_tracker_timeout, 1);
    pack.set_str(sp::dht_bootstrap_nodes, "dht.libtorrent.org:25401,router.bittorrent.com:6881,dht.transmissionbt.com:6881");
    // OpenSSL has no list of authorities on tvOS, so no https tracker could be asked otherwise. What
    // trackers say isn't trusted anyway: most of them are asked over plain UDP, and pieces are hashed.
    pack.set_bool(sp::validate_https_trackers, false);
    // The Apple TV has few cores, and the player needs some.
    pack.set_int(sp::aio_threads, 4);
    pack.set_int(sp::hashing_threads, 2);
    return pack;
}

- (void)startMagnet:(NSString *)magnetURI resumeData:(NSData *)resumeData {
    lt::error_code error;
    lt::add_torrent_params torrent = lt::parse_magnet_uri(std::string(magnetURI.UTF8String ?: ""), error);
    if (error) return;
    if (resumeData.length) {
        lt::error_code unread;
        auto known = lt::read_resume_data({(char const *)resumeData.bytes, (std::ptrdiff_t)resumeData.length}, unread);
        if (!unread && known.info_hashes == torrent.info_hashes) {
            known.trackers = torrent.trackers;
            known.tracker_tiers = torrent.tracker_tiers;
            torrent = std::move(known);
        }
    }
    for (auto const &tracker : _trackers)
        if (std::find(torrent.trackers.begin(), torrent.trackers.end(), tracker) == torrent.trackers.end()) torrent.trackers.push_back(tracker);
    torrent.save_path = _directory;
    torrent.max_connections = _maxPeers;
    torrent.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    // Nothing of a pack comes before it is known which file is wanted.
    torrent.flags |= lt::torrent_flags::default_dont_download;
    [self stop];

    auto session = std::make_unique<lt::session>(lt::session_params([self settings]));
    __weak TorrentEngine *weak = self;
    dispatch_queue_t queue = _queue;
    session->set_alert_notify([weak, queue] { dispatch_async(queue, ^{ [weak readAlerts]; }); });
    auto handle = session->add_torrent(std::move(torrent), error);
    if (error) return;
    dispatch_source_t clock = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(clock, DISPATCH_TIME_NOW, NSEC_PER_SEC, NSEC_PER_SEC / 10);
    dispatch_source_set_event_handler(clock, ^{ [weak ask]; });
    {
        std::lock_guard guard(_lock);
        _session = std::move(session);
        _torrent = handle;
        _clock = clock;
        if (_limit > 0) _torrent.set_download_limit((int)_limit);
    }
    dispatch_resume(clock);
    dispatch_async(queue, ^{ [weak readAlerts]; });
}

- (void)stop {
    std::unique_ptr<lt::session> session;
    NSMutableArray<DataBlock> *waiting = [NSMutableArray array];
    {
        std::lock_guard guard(_lock);
        if (!_session) return;
        session = std::move(_session);
        if (_clock) dispatch_source_cancel(_clock);
        _clock = nil;
        _torrent = {};
        _info.reset();
        _has.clear();
        _status = {};
        _priorities.clear();
        for (auto const &reader : _readers) [waiting addObjectsFromArray:reader.second];
        _readers.clear();
        [waiting addObjectsFromArray:_savers];
        [_savers removeAllObjects];
    }
    for (DataBlock block in waiting) block(nil);
    session->set_alert_notify([] {});
    session.reset();
}

- (void)pause { if (auto torrent = [self torrent]; torrent.is_valid()) torrent.pause(); }
- (void)resume { if (auto torrent = [self torrent]; torrent.is_valid()) torrent.resume(); }

- (lt::torrent_handle)torrent { std::lock_guard guard(_lock); return _torrent; }
- (BOOL)isActive { std::lock_guard guard(_lock); return _session != nullptr; }

- (void)retryMetadataDiscovery {
    auto torrent = [self torrent];
    if (!torrent.is_valid()) return;
    torrent.force_reannounce(0, -1, lt::torrent_handle::ignore_min_interval);
    torrent.force_dht_announce();
}

// MARK: - What libtorrent says

/// Asks for news of the swarm. The answers come as alerts.
- (void)ask {
    std::lock_guard guard(_lock);
    if (!_session) return;
    _torrent.post_status({});
    _session->post_session_stats();
}

- (void)readAlerts {
    // `stop` takes the session away; what is read here must not outlive it, so it waits its turn.
    std::vector<int> finished;
    std::vector<std::pair<DataBlock, NSData *>> answers;
    BOOL metadata = NO;
    {
        std::lock_guard guard(_lock);
        if (!_session) return;
        std::vector<lt::alert *> alerts;
        _session->pop_alerts(&alerts);
        for (lt::alert *alert : alerts) {
            if (auto *a = lt::alert_cast<lt::piece_finished_alert>(alert)) {
                [self piece:(int)a->piece_index finished:finished];
            } else if (auto *a = lt::alert_cast<lt::read_piece_alert>(alert)) {
                auto found = _readers.find((int)a->piece);
                if (found == _readers.end()) continue;
                NSData *data = nil;
                if (!a->error && a->buffer) {
                    boost::shared_array<char> buffer = a->buffer;
                    data = [[NSData alloc] initWithBytesNoCopy:buffer.get() length:a->size deallocator:^(void *, NSUInteger) { (void)buffer; }];
                }
                for (DataBlock block in found->second) answers.emplace_back(block, data);
                _readers.erase(found);
            } else if (auto *a = lt::alert_cast<lt::state_update_alert>(alert)) {
                for (auto const &status : a->status) {
                    for (int p = 0; p < status.pieces.size(); p++) if (status.pieces.get_bit(lt::piece_index_t(p))) [self piece:p finished:finished];
                    _status = status;
                    _status.pieces.clear();
                }
            } else if (auto *a = lt::alert_cast<lt::session_stats_alert>(alert)) {
                [self read:a->counters()];
            } else if (lt::alert_cast<lt::metadata_received_alert>(alert)) {
                metadata = [self learnMetadata] || metadata;
            } else if (lt::alert_cast<lt::torrent_checked_alert>(alert)) {
                metadata = [self learnMetadata] || metadata;
                _torrent.post_status(lt::torrent_handle::query_pieces);
            } else if (lt::alert_cast<lt::alerts_dropped_alert>(alert)) {
                _torrent.post_status(lt::torrent_handle::query_pieces);
            } else if (lt::alert_cast<lt::file_prio_alert>(alert)) {
                // Choosing a file sets the priority of all its pieces, some time later. What was
                // asked for single pieces in the meantime counts more.
                std::vector<std::pair<lt::piece_index_t, lt::download_priority_t>> own;
                for (auto const &p : _priorities) own.emplace_back(lt::piece_index_t(p.first), lt::download_priority_t(std::uint8_t(p.second)));
                if (!own.empty()) _torrent.prioritize_pieces(own);
            } else if (auto *a = lt::alert_cast<lt::save_resume_data_alert>(alert)) {
                auto bytes = lt::write_resume_data_buf(a->params);
                [self answerSavers:[NSData dataWithBytes:bytes.data() length:bytes.size()] in:answers];
            } else if (lt::alert_cast<lt::save_resume_data_failed_alert>(alert)) {
                [self answerSavers:nil in:answers];
            } else if (auto *a = lt::alert_cast<lt::peer_disconnected_alert>(alert)) {
                NSString *why = [NSString stringWithFormat:@"%s/%@", lt::operation_name(a->op), text(a->error.message())];
                _reasons[why] = @(_reasons[why].integerValue + 1);
                if (a->op == lt::operation_t::connect) _failures++;
            } else if (auto *a = lt::alert_cast<lt::tracker_reply_alert>(alert)) {
                _lastPeerSource = [NSString stringWithFormat:@"%s: %d peers", a->tracker_url(), a->num_peers];
            } else if (auto *a = lt::alert_cast<lt::dht_reply_alert>(alert)) {
                if (a->num_peers > 0) _lastPeerSource = [NSString stringWithFormat:@"DHT: %d peers", a->num_peers];
            }
        }
    }
    if (metadata && self.onMetadata) self.onMetadata();
    if (auto tell = self.onPieceFinished) for (int piece : finished) tell(piece);
    for (auto const &answer : answers) answer.first(answer.second);
}

/// All up to the next mark are called with the lock held.
- (void)piece:(int)piece finished:(std::vector<int> &)finished {
    if (piece < 0) return;
    if ((size_t)piece >= _has.size()) _has.resize(MAX(piece + 1, _info ? _info->num_pieces() : 0));
    if (_has[piece]) return;
    _has[piece] = true;
    finished.push_back(piece);
}

- (void)answerSavers:(NSData *)data in:(std::vector<std::pair<DataBlock, NSData *>> &)answers {
    for (DataBlock block in _savers) answers.emplace_back(block, data);
    [_savers removeAllObjects];
}

- (BOOL)learnMetadata {
    if (_info) return NO;
    _info = _torrent.torrent_file();
    if (!_info) return NO;
    _has.resize(_info->num_pieces());
    return YES;
}

- (void)read:(lt::span<std::int64_t const>)counters {
    static int const attempts = lt::find_metric_idx("peer.connection_attempts"), accepts = lt::find_metric_idx("peer.incoming_connections"),
        nodes = lt::find_metric_idx("dht.dht_nodes");
    if (attempts >= 0) _attempts = counters[attempts];
    if (accepts >= 0) _accepts = counters[accepts];
    if (nodes >= 0) _dhtNodes = (NSInteger)counters[nodes];
}

// MARK: - Files and pieces

- (BOOL)hasMetadata { std::lock_guard guard(_lock); return _info != nullptr; }
- (NSInteger)pieceLength { std::lock_guard guard(_lock); return _info ? _info->piece_length() : 0; }
- (NSInteger)pieceCount { std::lock_guard guard(_lock); return _info ? _info->num_pieces() : 0; }

- (NSArray<TKFile *> *)files {
    std::shared_ptr<lt::torrent_info const> info;
    { std::lock_guard guard(_lock); info = _info; }
    NSMutableArray<TKFile *> *files = [NSMutableArray array];
    if (!info) return files;
    auto const &layout = info->layout();
    for (auto index : layout.file_range()) {
        if (layout.pad_file_at(index)) continue;
        TKFile *file = [TKFile new];
        file.index = (int)index;
        file.path = text(layout.file_path(index, _directory));
        file.offset = layout.file_offset(index);
        file.length = layout.file_size(index);
        [files addObject:file];
    }
    return files;
}

- (void)selectFile:(NSInteger)fileIndex { [self chooseFile:fileIndex priority:lt::default_priority]; }
/// Never 0: the rest of the film should come too, and a file nobody wants goes to a file of leftovers.
- (void)prepareStreamingForFile:(NSInteger)fileIndex { [self chooseFile:fileIndex priority:lt::low_priority]; }

- (void)chooseFile:(NSInteger)fileIndex priority:(lt::download_priority_t)priority {
    std::lock_guard guard(_lock);
    if (!_info || fileIndex < 0 || fileIndex >= _info->num_files()) return;
    std::vector<lt::download_priority_t> files(_info->num_files(), lt::dont_download);
    files[fileIndex] = priority;
    _priorities.clear();
    _torrent.prioritize_files(files);
}

- (BOOL)hasPiece:(NSInteger)pieceIndex {
    std::lock_guard guard(_lock);
    return pieceIndex >= 0 && (size_t)pieceIndex < _has.size() && _has[pieceIndex];
}

- (void)readPiece:(NSInteger)pieceIndex completion:(DataBlock)completion {
    {
        std::lock_guard guard(_lock);
        if (_info && pieceIndex >= 0 && (size_t)pieceIndex < _has.size() && _has[pieceIndex]) {
            NSMutableArray<DataBlock> *__strong &readers = _readers[(int)pieceIndex];
            if (!readers) {
                readers = [NSMutableArray array];
                _torrent.read_piece(lt::piece_index_t((int)pieceIndex));
            }
            [readers addObject:[completion copy]];
            return;
        }
    }
    completion(nil);
}

- (BOOL)isPiece:(NSInteger)pieceIndex { return _info && pieceIndex >= 0 && pieceIndex < _info->num_pieces(); }

- (void)setPieceDeadline:(NSInteger)pieceIndex milliseconds:(NSInteger)ms {
    std::lock_guard guard(_lock);
    if ([self isPiece:pieceIndex]) _torrent.set_piece_deadline(lt::piece_index_t((int)pieceIndex), (int)ms);
}

- (void)clearPieceDeadline:(NSInteger)pieceIndex {
    std::lock_guard guard(_lock);
    if ([self isPiece:pieceIndex]) _torrent.reset_piece_deadline(lt::piece_index_t((int)pieceIndex));
}

- (void)setPiecePriority:(NSInteger)pieceIndex priority:(NSInteger)priority {
    std::lock_guard guard(_lock);
    if (![self isPiece:pieceIndex]) return;
    int const value = (int)MIN(7, MAX(0, priority));
    _priorities[(int)pieceIndex] = value;
    _torrent.piece_priority(lt::piece_index_t((int)pieceIndex), lt::download_priority_t(std::uint8_t(value)));
}

- (NSInteger)downloadLimit { std::lock_guard guard(_lock); return _limit; }
- (void)setDownloadLimit:(NSInteger)limit {
    std::lock_guard guard(_lock);
    if (_limit == MAX(0, limit)) return;
    _limit = MAX(0, limit);
    // The torrent's own limit: the session's leaves out peers in the home network.
    if (_torrent.is_valid()) _torrent.set_download_limit(_limit > 0 ? (int)MIN(_limit, INT_MAX) : -1);
}

- (void)saveResumeDataWithCompletionHandler:(DataBlock)completionHandler {
    {
        std::lock_guard guard(_lock);
        if (_session && _info) {
            [_savers addObject:[completionHandler copy]];
            if (_savers.count == 1) _torrent.save_resume_data(lt::torrent_handle::save_info_dict);
            return;
        }
    }
    completionHandler(nil);
}

// MARK: - The swarm

- (TKStats *)stats {
    std::lock_guard guard(_lock);
    TKStats *stats = [TKStats new];
    stats.downloadRate = _status.download_payload_rate;
    stats.numPeers = _status.num_peers;
    stats.numSeeds = _status.num_seeds;
    stats.progress = _info ? _status.progress : 0;
    stats.downloadedBytes = _status.total_wanted_done;
    return stats;
}

- (TKSwarmDiag *)diagnostics {
    std::lock_guard guard(_lock);
    TKSwarmDiag *swarm = [TKSwarmDiag new];
    swarm.numPeers = _status.num_peers;
    swarm.numSeeds = _status.num_seeds;
    swarm.numConnections = _status.num_connections;
    swarm.connectCandidates = _status.connect_candidates;
    swarm.listPeers = _status.list_peers;
    swarm.listSeeds = _status.list_seeds;
    swarm.torrentState = name(_status.state);
    swarm.totalWanted = _status.total_wanted;
    swarm.totalWantedDone = _status.total_wanted_done;
    swarm.allTimeDownload = _status.all_time_download;
    swarm.downloadRate = _status.download_payload_rate;
    swarm.uploadRate = _status.upload_payload_rate;
    swarm.outgoingAttempts = _attempts;
    swarm.incomingAccepts = _accepts;
    swarm.connectFailures = _failures;
    swarm.dhtNodes = _dhtNodes;
    swarm.disconnectReasons = _reasons;
    swarm.lastPeerSource = _lastPeerSource;
    return swarm;
}

@end
