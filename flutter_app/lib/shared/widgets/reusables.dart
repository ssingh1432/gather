import 'dart:async';
import 'dart:ui' as ui;

import 'package:audioplayers/audioplayers.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../core/supabase_client.dart';
import '../../core/l10n/app_l10n.dart';
import '../../features/data/repositories.dart';
import 'format_toolbar.dart';
import '../models/models.dart';
import '../services/feed_video_manager.dart';
import '../services/media_download_service.dart';
import '../services/post_view_tracker.dart';
import '../utils/time_ago.dart';
import 'auth_redirects.dart';

/// A crisp 1px bottom border for AppBars. The app's AppBarTheme runs at
/// elevation 0 (flat, no shadow), which reads clean on its own but leaves
/// the top bar with no visible edge against the content below — this
/// gives it a definite, professional separation line instead, the way
/// Instagram/Facebook/X's top bars are hairline-bordered rather than
/// shadowed.
PreferredSizeWidget appBarBottomBorder(BuildContext context) => PreferredSize(
      preferredSize: const Size.fromHeight(1),
      child: Container(height: 1, color: Theme.of(context).dividerColor),
    );

class ProfileAvatar extends StatelessWidget {
  final String? url;
  final double radius;
  const ProfileAvatar({super.key, this.url, this.radius = 20});
  @override
  Widget build(BuildContext context) => CircleAvatar(
        radius: radius,
        backgroundImage: (url != null && url!.isNotEmpty) ? CachedNetworkImageProvider(url!) : null,
        child: url == null || url!.isEmpty ? Icon(Icons.person, size: radius) : null,
      );
}

/// Rich, highly-interactive feed post card: avatar + name + timestamp,
/// location/feeling line, hashtag-style tags, an optional embedded preview
/// of a quoted/replied-to post, an image, and a full action bar (like,
/// comment, share, bookmark) plus a report/quote-share overflow menu.
class PostCard extends StatelessWidget {
  final PostModel post;
  final VoidCallback onLike;
  final VoidCallback onBookmark;
  final VoidCallback onComment;
  final bool liked;
  final bool bookmarked;

  /// The card's own thick bottom divider (the visual "gap" between one
  /// post and the next). Set to false only when something else — namely
  /// HomeFeedScreen's inline comments panel — renders immediately below
  /// this card on the same background and needs to visually continue as
  /// one card instead of being cut off by it. Every other usage
  /// (CommunityDetailScreen, PostRepliesScreen, PostDetailScreen) leaves
  /// this at its default so their spacing is completely unchanged.
  final bool showBottomDivider;

  const PostCard({
    super.key,
    required this.post,
    required this.onLike,
    required this.onBookmark,
    required this.onComment,
    this.liked = false,
    this.bookmarked = false,
    this.showBottomDivider = true,
  });

  void _openAuthorProfile(BuildContext context) {
    if (post.authorId.isEmpty) return;
    context.push('/user?id=${post.authorId}');
  }

  String get _shareUrl => 'https://eiquoab.xyz/post?id=${post.id}';

  String get _shareText => post.textContent.isNotEmpty ? post.textContent : 'Check out this post on NollyJolly';

  Future<void> _launchShare(BuildContext context, Uri uri, {String target = 'external'}) async {
    final uid = SupabaseConfig.currentUserId;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't open that app. It may not be installed.")),
      );
      return;
    }
    if (uid != null) await FeedRepository().sharePost(post.id, uid, target: target);
  }

  Future<void> _openShareSheet(BuildContext context) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) {
      redirectToLogin(context, redirect: '/', message: 'Please log in or create an account to share posts.');
      return;
    }
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Align(alignment: Alignment.centerLeft, child: Text('Share to', style: TextStyle(fontWeight: FontWeight.w600))),
            ),
            SizedBox(
              height: 92,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  _ShareAppButton(
                    label: 'WhatsApp',
                    icon: FontAwesomeIcons.whatsapp,
                    color: const Color(0xFF25D366),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _launchShare(context, Uri.parse('https://wa.me/?text=${Uri.encodeComponent('$_shareText\n\n$_shareUrl')}'));
                    },
                  ),
                  _ShareAppButton(
                    label: 'Facebook',
                    icon: FontAwesomeIcons.facebook,
                    color: const Color(0xFF1877F2),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _launchShare(context, Uri.parse('https://www.facebook.com/sharer/sharer.php?u=${Uri.encodeComponent(_shareUrl)}'));
                    },
                  ),
                  _ShareAppButton(
                    label: 'X',
                    icon: FontAwesomeIcons.xTwitter,
                    color: Theme.of(sheetContext).colorScheme.onSurface,
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _launchShare(context, Uri.parse('https://twitter.com/intent/tweet?text=${Uri.encodeComponent(_shareText)}&url=${Uri.encodeComponent(_shareUrl)}'));
                    },
                  ),
                  _ShareAppButton(
                    label: 'Telegram',
                    icon: FontAwesomeIcons.telegram,
                    color: const Color(0xFF26A5E4),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _launchShare(context, Uri.parse('https://t.me/share/url?url=${Uri.encodeComponent(_shareUrl)}&text=${Uri.encodeComponent(_shareText)}'));
                    },
                  ),
                  _ShareAppButton(
                    label: 'TikTok',
                    icon: FontAwesomeIcons.tiktok,
                    color: Theme.of(sheetContext).colorScheme.onSurface,
                    // TikTok has no public web-share intent for arbitrary links, so this
                    // just opens the app (if installed) — the link is already on the
                    // clipboard so it's a one-paste share into a TikTok post/bio/DM.
                    onTap: () async {
                      Navigator.pop(sheetContext);
                      await Clipboard.setData(ClipboardData(text: _shareUrl));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Link copied — opening TikTok to paste it in.')),
                        );
                      }
                      final opened = await launchUrl(Uri.parse('tiktok://'), mode: LaunchMode.externalApplication);
                      if (!opened) {
                        await launchUrl(Uri.parse('https://www.tiktok.com/'), mode: LaunchMode.externalApplication);
                      }
                      await FeedRepository().sharePost(post.id, uid, target: 'external');
                    },
                  ),
                  _ShareAppButton(
                    label: 'Mail',
                    icon: FontAwesomeIcons.envelope,
                    color: Theme.of(sheetContext).colorScheme.secondary,
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _launchShare(
                        context,
                        Uri(scheme: 'mailto', queryParameters: {'subject': 'Check this out on NollyJolly', 'body': '$_shareText\n\n$_shareUrl'}),
                      );
                    },
                  ),
                  _ShareAppButton(
                    label: 'Copy link',
                    icon: FontAwesomeIcons.link,
                    color: Theme.of(sheetContext).colorScheme.outline,
                    onTap: () async {
                      Navigator.pop(sheetContext);
                      await Clipboard.setData(ClipboardData(text: _shareUrl));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Link copied.')));
                      }
                      await FeedRepository().sharePost(post.id, uid, target: 'external');
                    },
                  ),
                ],
              ),
            ),
            const Divider(height: 20),
            ListTile(
              leading: const Icon(Icons.more_horiz),
              title: const Text('More apps'),
              subtitle: const Text('Everything else installed on your device'),
              onTap: () async {
                Navigator.pop(sheetContext);
                await Share.share('$_shareText\n\n$_shareUrl');
                await FeedRepository().sharePost(post.id, uid, target: 'external');
              },
            ),
            ListTile(
              leading: const Icon(Icons.repeat),
              title: const Text('Share to your feed'),
              subtitle: const Text('Post this to your own feed with a comment'),
              onTap: () async {
                Navigator.pop(sheetContext);
                await FeedRepository().sharePost(post.id, uid, target: 'feed');
                if (context.mounted) context.push('/create-post?quotePostId=${post.id}');
              },
            ),
          ],
        ),
      ),
    );
  }

  void _openOverflowMenu(BuildContext context) {
    final isOwner = post.authorId.isNotEmpty && post.authorId == SupabaseConfig.currentUserId;
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.link),
              title: const Text('Copy link'),
              onTap: () async {
                Navigator.pop(sheetContext);
                await Clipboard.setData(ClipboardData(text: 'https://eiquoab.xyz/post?id=${post.id}'));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Link copied.')));
                }
              },
            ),
            if (isOwner) ...[
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Edit post'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  context.push('/edit-post?postId=${post.id}');
                },
              ),
              ListTile(
                leading: Icon(post.isPinned ? Icons.push_pin : Icons.push_pin_outlined),
                title: Text(post.isPinned ? 'Unpin from profile' : 'Pin to profile'),
                onTap: () async {
                  Navigator.pop(sheetContext);
                  try {
                    if (post.isPinned) {
                      await PostRepository().unpinPost(post.id);
                    } else {
                      await PostRepository().pinPost(post.id);
                    }
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not update pin status.')));
                    }
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.archive_outlined),
                title: const Text('Archive post'),
                subtitle: const Text('Hides it from your profile and feed — not deleted'),
                onTap: () async {
                  Navigator.pop(sheetContext);
                  try {
                    await PostRepository().archivePost(post.id);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Post archived.')));
                    }
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not archive post.')));
                    }
                  }
                },
              ),
              ListTile(
                leading: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
                title: Text('Delete post', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                onTap: () async {
                  Navigator.pop(sheetContext);
                  final confirmed = await showDialog<bool>(
                    context: context,
                    builder: (dialogContext) => AlertDialog(
                      title: const Text('Delete this post?'),
                      content: const Text('This cannot be undone.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
                        TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
                      ],
                    ),
                  );
                  if (confirmed == true) {
                    try {
                      await PostRepository().deletePost(post.id);
                    } catch (_) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not delete post.')));
                      }
                    }
                  }
                },
              ),
            ],
            ListTile(
              leading: Icon(Icons.flag_outlined, color: Theme.of(context).colorScheme.error),
              title: Text('Report post', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () {
                Navigator.pop(sheetContext);
                final uid = SupabaseConfig.currentUserId;
                if (uid == null) {
                  redirectToLogin(context, redirect: '/', message: 'Please log in or create an account to report content.');
                  return;
                }
                context.push('/report?postId=${post.id}');
              },
            ),
          ],
        ),
      ),
    );
  }

  void _openLikersSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => _PeopleSheet(
        title: 'Liked by ${post.likeCount}',
        fetcher: () => FeedRepository().likersOf(post.id),
        emptyLabel: 'No likes yet',
        emptyIcon: Icons.favorite_border,
      ),
    );
  }

  void _openSharersSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => _PeopleSheet(
        title: 'Shared by ${post.shareCount}',
        fetcher: () => FeedRepository().sharersOf(post.id),
        emptyLabel: 'No shares yet',
        emptyIcon: Icons.repeat,
      ),
    );
  }

  void _openDownloadersSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => _PeopleSheet(
        title: 'Downloaded by ${post.downloadCount}',
        fetcher: () => FeedRepository().downloadersOf(post.id),
        emptyLabel: 'No downloads yet',
        emptyIcon: Icons.download_outlined,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Container(
        margin: EdgeInsets.only(bottom: showBottomDivider ? 8 : 0),
        decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          border: showBottomDivider ? Border(bottom: BorderSide(color: Theme.of(context).dividerColor, width: 8)) : null,
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: _PostHeader(post: post, onTapAuthor: () => _openAuthorProfile(context), onTapMore: () => _openOverflowMenu(context)),
          ),
          if ((post.location != null && post.location!.isNotEmpty) ||
              (post.feeling != null && post.feeling!.isNotEmpty) ||
              post.mentionedUsernames.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
              child: _FeelingLocationLine(post: post),
            ),
          if (post.textContent.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: _ExpandableText(post.textContent),
            ),
          if (post.tags.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: _TagChips(tags: post.tags),
            ),
          if (post.linkPreviewUrl != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: _FeedLinkPreview(post: post),
            ),
          if (post.replyTo != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: _QuotedPostCard(quoted: post.replyTo!),
            ),
          // Media is deliberately outside any horizontal padding — full
          // device width, flush left and right, no rounded corners.
          // Facebook-style, not a card-inset thumbnail.
          //
          // A post can carry more than one attachment (image + video +
          // audio + document together — see the composer's upload step).
          // The single-item branches below are untouched so the common
          // case (0 or 1 attachment) renders exactly as before; a
          // carousel only appears when there's genuinely more than one.
          if (post.mediaItems.length > 1)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _PostMediaCarousel(post: post, liked: liked, onLike: onLike),
            )
          else if (post.displayImageUrl != null && (post.isVideo || (!post.isAudio && !post.isDocument)))
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: post.isSensitive
                  ? _SensitiveContentGate(child: _PostMedia(post: post, liked: liked, onLike: onLike))
                  : _PostMedia(post: post, liked: liked, onLike: onLike),
            )
          else if (post.isAudio && post.imageUrl != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: _PostAudioCard(url: post.imageUrl!),
            )
          else if (post.isDocument && post.imageUrl != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: _PostDocumentCard(url: post.imageUrl!),
            )
          else if (post.isPoll)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: _PostPollCard(postId: post.id),
            )
          else if (post.isEvent)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: _PostEventCard(postId: post.id),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: _PostActionBar(
              post: post,
              liked: liked,
              bookmarked: bookmarked,
              onLike: onLike,
              onComment: onComment,
              onBookmark: onBookmark,
              onShare: () => _openShareSheet(context),
              onShowLikers: () => _openLikersSheet(context),
              onShowSharers: () => _openSharersSheet(context),
              onShowDownloaders: () => _openDownloadersSheet(context),
            ),
          ),
        ]),
      );
}


/// The media block of a post: image or video preview, wrapped so that:
/// - a single tap opens the full-screen [MediaViewerScreen]
/// - a double tap likes the post (Instagram-style) with a heart pop
///   animation, without ever un-liking on a repeat double tap
/// - a small download button in the corner saves the media directly from
///   the feed, without needing to open the viewer first
///
/// Videos autoplay muted and looping once they become the single "most
/// visible" video across the whole scroll — see [FeedVideoManager], which
/// only ever keeps one live `VideoPlayerController` alive at a time
/// regardless of how many video posts are loaded, so this stays cheap in
/// a long scrolling feed. Blurs whatever [child] is (media, in practice) behind a "Sensitive
/// content" notice until tapped — the same tap-to-reveal contract as
/// Twitter/X's content warnings. Safe search filters these posts out of
/// the feed entirely server-side; this gate is what everyone else sees.
class _SensitiveContentGate extends StatefulWidget {
  const _SensitiveContentGate({required this.child});
  final Widget child;

  @override
  State<_SensitiveContentGate> createState() => _SensitiveContentGateState();
}

class _SensitiveContentGateState extends State<_SensitiveContentGate> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    if (_revealed) return widget.child;
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      label: AppL10n.of(context).postSensitiveHidden,
      excludeSemantics: true,
      onTap: () => setState(() => _revealed = true),
      child: GestureDetector(
      onTap: () => setState(() => _revealed = true),
      child: Stack(
        alignment: Alignment.center,
        children: [
          ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: IgnorePointer(child: widget.child),
          ),
          Container(color: Colors.black.withValues(alpha: 0.25)),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.white, size: 28),
              const SizedBox(height: 6),
              const Text('Sensitive content', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text('Tap to view', style: theme.textTheme.bodySmall?.copyWith(color: Colors.white70)),
            ],
          ),
        ],
      ),
    ),
    );
  }
}

class _PostAudioCard extends StatefulWidget {
  const _PostAudioCard({required this.url});
  final String url;

  @override
  State<_PostAudioCard> createState() => _PostAudioCardState();
}

class _PostAudioCardState extends State<_PostAudioCard> {
  final _player = AudioPlayer();
  bool _playing = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  @override
  void initState() {
    super.initState();
    _player.onPlayerStateChanged.listen((s) {
      if (mounted) setState(() => _playing = s == PlayerState.playing);
    });
    _player.onPositionChanged.listen((p) {
      if (mounted) setState(() => _position = p);
    });
    _player.onDurationChanged.listen((d) {
      if (mounted) setState(() => _duration = d);
    });
    _player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _position = Duration.zero);
    });
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_playing) {
      await _player.pause();
    } else {
      await _player.play(UrlSource(widget.url));
    }
  }

  String _fmt(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          IconButton(
            icon: Icon(_playing ? Icons.pause_circle_filled : Icons.play_circle_filled, size: 36),
            tooltip: _playing ? AppL10n.of(context).audioPause : AppL10n.of(context).audioPlay,
            onPressed: _toggle,
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(
                  value: _duration.inMilliseconds == 0 ? 0 : _position.inMilliseconds / _duration.inMilliseconds,
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(2),
                ),
                const SizedBox(height: 4),
                Text('${_fmt(_position)} / ${_fmt(_duration)}', style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PostDocumentCard extends StatelessWidget {
  const _PostDocumentCard({required this.url});
  final String url;

  String get _fileName {
    final decoded = Uri.decodeFull(url.split('/').last.split('?').first);
    return decoded.isEmpty ? 'Document' : decoded;
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            const Icon(Icons.description_outlined, size: 32),
            const SizedBox(width: 10),
            Expanded(child: Text(_fileName, overflow: TextOverflow.ellipsis, maxLines: 1)),
            const Icon(Icons.open_in_new, size: 18),
          ],
        ),
      ),
    );
  }
}


class _PostPollCard extends StatefulWidget {
  const _PostPollCard({required this.postId});
  final String postId;

  @override
  State<_PostPollCard> createState() => _PostPollCardState();
}

class _PostPollCardState extends State<_PostPollCard> {
  Map<String, dynamic>? _poll;
  bool _loading = true;
  bool _voting = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final poll = await PostRepository().getPollForPost(widget.postId, userId: SupabaseConfig.currentUserId);
      if (mounted) setState(() { _poll = poll; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _vote(String optionId, bool alreadyVoted, bool allowMultiple) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null || _voting || _poll == null) return;

    // Optimistic update: flip the local vote state immediately so the tap
    // feels instant, then sync with the server in the background. If the
    // server call fails, revert to the snapshot taken before the tap.
    final snapshot = Map<String, dynamic>.from(_poll!);
    setState(() {
      _voting = true;
      _poll = _optimisticPollState(_poll!, optionId, alreadyVoted, allowMultiple);
    });

    try {
      if (alreadyVoted) {
        await PostRepository().unvotePollOption(pollId: _poll!['id'], optionId: optionId, userId: uid);
      } else {
        await PostRepository().votePoll(pollId: _poll!['id'], optionId: optionId, userId: uid, allowMultiple: allowMultiple);
      }
      // Reconcile with the server's real counts in the background — covers
      // concurrent votes from other users landing at the same time.
      unawaited(_load());
    } catch (e) {
      // Revert to the pre-tap snapshot; most failures (network blip) just
      // don't visibly stick and the user can retry. A poll-closed
      // rejection from the new server-side expiry trigger is worth a
      // word, though, since silently reverting would look like a bug
      // rather than "the poll ended while you were looking at it".
      if (mounted) {
        setState(() => _poll = snapshot);
        if (e is PostgrestException && e.code == 'P0001') {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(e.message)),
          );
          unawaited(_load());
        }
      }
    } finally {
      if (mounted) setState(() => _voting = false);
    }
  }

  /// Computes what the poll's options/vote counts *should* look like right
  /// after a tap, without waiting for the round trip. Mirrors the same
  /// allow-multiple-vs-single-choice logic as [PostRepository.votePoll].
  Map<String, dynamic> _optimisticPollState(Map<String, dynamic> poll, String optionId, bool alreadyVoted, bool allowMultiple) {
    final options = (poll['options'] as List).cast<Map<String, dynamic>>().map((o) => Map<String, dynamic>.from(o)).toList();
    var total = poll['total_votes'] as int;
    if (alreadyVoted) {
      final idx = options.indexWhere((o) => o['id'] == optionId);
      if (idx != -1) {
        options[idx]['vote_count'] = (options[idx]['vote_count'] as int) - 1;
        options[idx]['voted_by_me'] = false;
      }
    } else {
      if (!allowMultiple) {
        // Single-choice: clear any other option this user had selected.
        for (final o in options) {
          if (o['voted_by_me'] == true) {
            o['vote_count'] = (o['vote_count'] as int) - 1;
            o['voted_by_me'] = false;
          }
        }
      }
      final idx = options.indexWhere((o) => o['id'] == optionId);
      if (idx != -1) {
        options[idx]['vote_count'] = (options[idx]['vote_count'] as int) + 1;
        options[idx]['voted_by_me'] = true;
      }
    }
    final wasVotedAtAll = (poll['options'] as List).cast<Map<String, dynamic>>().any((o) => o['voted_by_me'] == true);
    final isVotedAtAll = options.any((o) => o['voted_by_me'] == true);
    if (!wasVotedAtAll && isVotedAtAll) total += 1;
    if (wasVotedAtAll && !isVotedAtAll) total -= 1;
    return {...poll, 'options': options, 'total_votes': total};
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const SizedBox(height: 60, child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
    final poll = _poll;
    if (poll == null) return const SizedBox.shrink();

    final options = (poll['options'] as List).cast<Map<String, dynamic>>();
    final total = poll['total_votes'] as int;
    final allowMultiple = poll['allow_multiple'] == true;
    final hasVoted = options.any((o) => o['voted_by_me'] == true);
    final expiresAtRaw = poll['expires_at'] as String?;
    final expiresAt = expiresAtRaw == null ? null : DateTime.tryParse(expiresAtRaw);
    final isExpired = expiresAt != null && expiresAt.isBefore(DateTime.now());

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(poll['question'] as String, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 10),
          for (final option in options) ...[
            _PollOptionBar(
              text: option['option_text'] as String,
              voteCount: option['vote_count'] as int,
              total: total,
              votedByMe: option['voted_by_me'] == true,
              showResults: hasVoted || isExpired,
              onTap: isExpired ? null : () => _vote(option['id'] as String, option['voted_by_me'] == true, allowMultiple),
            ),
            const SizedBox(height: 6),
          ],
          Text(
            '$total vote${total == 1 ? '' : 's'}${allowMultiple ? ' · multiple choice' : ''}'
            '${isExpired ? ' · Poll closed' : (expiresAt != null ? ' · ${_pollTimeLeft(expiresAt)}' : '')}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  String _pollTimeLeft(DateTime expiresAt) {
    final remaining = expiresAt.difference(DateTime.now());
    if (remaining.inDays >= 1) return 'Ends in ${remaining.inDays}d';
    if (remaining.inHours >= 1) return 'Ends in ${remaining.inHours}h';
    return 'Ends in ${remaining.inMinutes.clamp(1, 59)}m';
  }
}

class _PollOptionBar extends StatelessWidget {
  const _PollOptionBar({
    required this.text,
    required this.voteCount,
    required this.total,
    required this.votedByMe,
    required this.showResults,
    required this.onTap,
  });

  final String text;
  final int voteCount;
  final int total;
  final bool votedByMe;
  final bool showResults;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final pct = total == 0 ? 0.0 : voteCount / total;
    final color = Theme.of(context).colorScheme.primary;
    return Semantics(
      button: true,
      selected: votedByMe,
      label: showResults ? AppL10n.of(context).pollVotesPct(text, voteCount, (pct * 100).round()) : text,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Stack(
        children: [
          if (showResults)
            Positioned.fill(
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: pct,
                child: Container(decoration: BoxDecoration(color: color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(8))),
              ),
            ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(border: Border.all(color: color.withValues(alpha: 0.4)), borderRadius: BorderRadius.circular(8)),
            child: Row(
              children: [
                if (votedByMe) Icon(Icons.check_circle, size: 16, color: color) else const SizedBox(width: 16),
                const SizedBox(width: 6),
                Expanded(child: Text(text)),
                if (showResults) Text('${(pct * 100).round()}%', style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    ),
    );
  }
}

class _PostEventCard extends StatefulWidget {
  const _PostEventCard({required this.postId});
  final String postId;

  @override
  State<_PostEventCard> createState() => _PostEventCardState();
}

class _PostEventCardState extends State<_PostEventCard> {
  Map<String, dynamic>? _event;
  bool _loading = true;
  bool _updating = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final event = await PostRepository().getEventForPost(widget.postId, userId: SupabaseConfig.currentUserId);
      if (mounted) setState(() { _event = event; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setStatus(String status) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null || _updating) return;
    setState(() => _updating = true);
    try {
      final current = _event?['my_status'];
      if (current == status) {
        await PostRepository().clearEventRsvp(eventId: _event!['id'], userId: uid);
      } else {
        await PostRepository().setEventRsvp(eventId: _event!['id'], userId: uid, status: status);
      }
      await _load();
    } catch (_) {
      // Best-effort RSVP — silent failure just leaves the button unchanged.
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  String _fmtDate(String iso) {
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return '';
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final hour = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final ampm = dt.hour >= 12 ? 'PM' : 'AM';
    return '${months[dt.month - 1]} ${dt.day}, ${dt.year} · ${hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')} $ampm';
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const SizedBox(height: 60, child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
    final event = _event;
    if (event == null) return const SizedBox.shrink();
    final myStatus = event['my_status'] as String?;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.event, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(event['title'] as String, style: const TextStyle(fontWeight: FontWeight.w600))),
          ]),
          const SizedBox(height: 6),
          Text(_fmtDate(event['starts_at'] as String), style: Theme.of(context).textTheme.bodySmall),
          if ((event['location_text'] as String?)?.isNotEmpty == true)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(event['location_text'] as String, style: Theme.of(context).textTheme.bodySmall),
            ),
          if ((event['online_url'] as String?)?.isNotEmpty == true)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: InkWell(
                onTap: () => launchUrl(Uri.parse(event['online_url'] as String), mode: LaunchMode.externalApplication),
                child: Text('Join online', style: TextStyle(color: Theme.of(context).colorScheme.primary)),
              ),
            ),
          const SizedBox(height: 10),
          Row(
            children: [
              _RsvpChip(label: 'Going', selected: myStatus == 'going', onTap: () => _setStatus('going')),
              const SizedBox(width: 8),
              _RsvpChip(label: 'Interested', selected: myStatus == 'interested', onTap: () => _setStatus('interested')),
              const Spacer(),
              Text('${event['going_count']} going', style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ],
      ),
    );
  }
}

class _RsvpChip extends StatelessWidget {
  const _RsvpChip({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(label: Text(label), selected: selected, onSelected: (_) => onTap());
  }
}


/// Wraps [_PostMedia]/[_PostAudioCard]/[_PostDocumentCard] for posts with
/// more than one attachment, in a swipeable PageView with a dot
/// indicator — the common single-attachment path never touches this
/// widget, so existing rendering is unchanged for the vast majority of
/// posts.
class _PostMediaCarousel extends StatefulWidget {
  const _PostMediaCarousel({required this.post, required this.liked, required this.onLike});
  final PostModel post;
  final bool liked;
  final VoidCallback onLike;

  @override
  State<_PostMediaCarousel> createState() => _PostMediaCarouselState();
}

class _PostMediaCarouselState extends State<_PostMediaCarousel> {
  final _controller = PageController();
  int _page = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// A single-item view of [widget.post] standing in for one carousel
  /// page, so [_PostMedia] (which reads imageUrl/mediaType/isVideo off a
  /// whole PostModel) can be reused unmodified for the image/video case.
  PostModel _pageModel(PostMediaItem item) => PostModel(
        id: widget.post.id,
        authorId: widget.post.authorId,
        textContent: widget.post.textContent,
        createdAt: widget.post.createdAt,
        authorUsername: widget.post.authorUsername,
        authorAvatarUrl: widget.post.authorAvatarUrl,
        communityId: widget.post.communityId,
        imageUrl: item.mediaUrl,
        thumbnailUrl: item.thumbnailUrl,
        mediaType: item.mediaType,
        mediaUpdatedAt: widget.post.mediaUpdatedAt,
        isSensitive: widget.post.isSensitive,
        visibility: widget.post.visibility,
        contentType: widget.post.contentType,
      );

  Widget _buildPage(PostMediaItem item) {
    switch (item.mediaType) {
      case 'audio':
        return Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: _PostAudioCard(url: item.mediaUrl));
      case 'document':
        return Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: _PostDocumentCard(url: item.mediaUrl));
      case 'image':
      case 'video':
      default:
        final pageModel = _pageModel(item);
        return widget.post.isSensitive
            ? _SensitiveContentGate(child: _PostMedia(post: pageModel, liked: widget.liked, onLike: widget.onLike))
            : _PostMedia(post: pageModel, liked: widget.liked, onLike: widget.onLike);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.post.mediaItems;
    return Column(
      children: [
        SizedBox(
          height: 360,
          child: PageView.builder(
            controller: _controller,
            itemCount: items.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (context, i) => _buildPage(items[i]),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(
            items.length,
            (i) => AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: i == _page ? 16 : 6,
              height: 6,
              decoration: BoxDecoration(
                color: i == _page ? Theme.of(context).colorScheme.primary : Theme.of(context).dividerColor,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _PostMedia extends StatefulWidget {
  const _PostMedia({required this.post, required this.liked, required this.onLike});
  final PostModel post;
  final bool liked;
  final VoidCallback onLike;

  @override
  State<_PostMedia> createState() => _PostMediaState();
}

class _PostMediaState extends State<_PostMedia> with SingleTickerProviderStateMixin {
  late final AnimationController _heartController;
  late final Animation<double> _heartScale;
  bool _showHeart = false;
  bool _downloading = false;

  @override
  void initState() {
    super.initState();
    _heartController = AnimationController(vsync: this, duration: const Duration(milliseconds: 550));
    _heartScale = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0.0, end: 1.2).chain(CurveTween(curve: Curves.easeOutBack)), weight: 55),
      TweenSequenceItem(tween: Tween(begin: 1.2, end: 1.0), weight: 20),
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.0), weight: 15),
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.0).chain(CurveTween(curve: Curves.easeIn)), weight: 10),
    ]).animate(_heartController);
  }

  @override
  void dispose() {
    _heartController.dispose();
    super.dispose();
  }

  void _handleDoubleTap() {
    setState(() => _showHeart = true);
    _heartController.forward(from: 0).whenComplete(() {
      if (mounted) setState(() => _showHeart = false);
    });
    if (!widget.liked) widget.onLike();
  }

  String get _mediaUrl => widget.post.imageUrl ?? widget.post.displayImageUrl ?? '';

  void _openViewer(BuildContext context) {
    if (_mediaUrl.isEmpty) return;
    final type = widget.post.isVideo ? 'video' : 'image';
    context.push('/media?url=${Uri.encodeComponent(_mediaUrl)}&type=$type');
  }

  Future<void> _download(BuildContext context) async {
    if (_downloading || _mediaUrl.isEmpty) return;
    setState(() => _downloading = true);
    try {
      await saveMediaToDevice(url: _mediaUrl, isVideo: widget.post.isVideo);
      final uid = SupabaseConfig.maybeClient?.auth.currentUser?.id;
      if (uid != null) {
        // Best-effort — a missed download log shouldn't block the save
        // the person actually cares about.
        unawaited(SupabaseConfig.client.rpc('log_post_download', params: {'p_post_id': widget.post.id}));
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(widget.post.isVideo ? 'Video saved.' : 'Photo saved.')));
      }
    } on MediaDownloadException catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not save media. Please try again.')));
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return VisibilityDetector(
      key: ValueKey('post-view-${widget.post.id}'),
      onVisibilityChanged: (info) {
        if (info.visibleFraction > 0.6) PostViewTracker.instance.maybeCount(widget.post.id);
      },
      child: ClipRect(
        child: GestureDetector(
          onTap: () => _openViewer(context),
          onDoubleTap: _handleDoubleTap,
          child: Stack(
            alignment: Alignment.center,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.75),
                child: widget.post.isVideo
                    ? _AutoplayVideo(postId: widget.post.id, url: _mediaUrl)
                    : _AutoAspectImage(post: widget.post),
              ),
              IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _showHeart ? 1 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: ScaleTransition(
                    scale: _heartScale,
                    child: const Icon(Icons.favorite, color: Colors.white, size: 84, shadows: [Shadow(blurRadius: 12, color: Colors.black45)]),
                  ),
                ),
              ),
              Positioned(
                top: 8,
                right: 8,
                child: _MediaIconButton(
                  icon: _downloading ? null : Icons.download_outlined,
                  loading: _downloading,
                  onTap: () => _download(context),
                  tooltip: 'Download',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shows the image at its real aspect ratio (letterboxed within a max
/// height, never cropped) instead of force-fitting a fixed 220px box —
/// matches "full screen / as it is originally" rather than Instagram's
/// classic square crop.
class _AutoAspectImage extends StatefulWidget {
  const _AutoAspectImage({required this.post});
  final PostModel post;

  @override
  State<_AutoAspectImage> createState() => _AutoAspectImageState();
}

class _AutoAspectImageState extends State<_AutoAspectImage> {
  double? _aspectRatio;
  ImageStream? _stream;
  String? _resolvedUrl;
  late final ImageStreamListener _listener;

  @override
  void initState() {
    super.initState();
    _listener = ImageStreamListener((info, _) {
      if (!mounted) return;
      final w = info.image.width.toDouble();
      final h = info.image.height.toDouble();
      if (h > 0) setState(() => _aspectRatio = w / h);
    });
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  void _resolve(ImageProvider provider) {
    final stream = provider.resolve(const ImageConfiguration());
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = stream..addListener(_listener);
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.post.displayImageUrl;
    if (url == null) return const SizedBox.shrink();
    final provider = CachedNetworkImageProvider(url, cacheKey: widget.post.imageCacheKey);
    if (_resolvedUrl != url) {
      _resolvedUrl = url;
      WidgetsBinding.instance.addPostFrameCallback((_) => _resolve(provider));
    }
    // No clamp here: clamping the box's ratio away from the image's real
    // ratio was exactly what caused tall screenshots to letterbox with
    // gaps on the sides instead of filling the width. SizedBox below
    // forces full width unconditionally; AspectRatio then derives height
    // from the real ratio, so the box always matches the image exactly —
    // full-bleed left and right with nothing cropped, no gaps.
    final ratio = _aspectRatio ?? (4 / 5);
    return SizedBox(
      width: double.infinity,
      child: AspectRatio(
        aspectRatio: ratio,
        child: CachedNetworkImage(
          imageUrl: url,
          cacheKey: widget.post.imageCacheKey,
          // Box now always matches the image's true ratio, so cover and
          // contain are equivalent here — cover avoids any 1px rounding
          // gap at the edges.
          fit: BoxFit.cover,
          memCacheWidth: 1080,
          fadeInDuration: const Duration(milliseconds: 120),
          placeholder: (context, url) => const SkeletonBox(height: 220),
          errorWidget: (context, url, error) => const Center(child: Icon(Icons.broken_image_outlined)),
        ),
      ),
    );
  }
}

/// Autoplays muted, looping, and without sound controls right in the feed
/// — like every short-video feed does — but only while it's the single
/// "most visible" video across the whole scroll (see [FeedVideoManager]).
/// Falls back to a static play-button placeholder otherwise, so only one
/// real `VideoPlayerController` is ever alive at a time.
class _AutoplayVideo extends StatefulWidget {
  const _AutoplayVideo({required this.postId, required this.url});
  final String postId;
  final String url;

  @override
  State<_AutoplayVideo> createState() => _AutoplayVideoState();
}

class _AutoplayVideoState extends State<_AutoplayVideo> {
  // Shared across every _AutoplayVideo instance (not per-post) so toggling
  // sound once carries forward as the person scrolls to the next video —
  // same behavior as TikTok/Reels remembering the last mute choice rather
  // than resetting to muted on every new video. Starts unmuted per
  // request (sound on by default), unlike the muted-by-default convention
  // most feeds use.
  static bool _globallyMuted = false;

  VideoPlayerController? _controller;
  bool _initializing = false;
  bool _failed = false;
  // Bumped every time we start a new init attempt so a slow/hung request
  // from a previous scroll position can't clobber state after the user
  // has already scrolled past and a newer request has taken over.
  int _generation = 0;

  // Rewind/forward-5s controls stay hidden until the video is tapped, then
  // auto-hide after a few seconds — same reveal-then-fade pattern as
  // YouTube/Instagram's in-feed scrubber, so the autoplay view stays
  // uncluttered until someone actually wants to seek. The mute toggle
  // (below) is deliberately NOT part of this reveal-on-tap group — it
  // stays permanently visible, since sound on/off is state the person
  // needs to see at a glance, not a control they dig for.
  bool _controlsVisible = false;
  Timer? _hideControlsTimer;

  @override
  void initState() {
    super.initState();
    FeedVideoManager.instance.activePostId.addListener(_onActiveChanged);
  }

  @override
  void dispose() {
    FeedVideoManager.instance.activePostId.removeListener(_onActiveChanged);
    FeedVideoManager.instance.reportDisposed(widget.postId);
    _generation++; // invalidate any in-flight init for this instance
    _hideControlsTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  bool get _isActive => FeedVideoManager.instance.activePostId.value == widget.postId;

  Future<void> _onActiveChanged() async {
    if (!mounted) return;
    if (_isActive && _controller == null && !_initializing) {
      await _startInit();
    } else if (!_isActive && _controller != null) {
      final c = _controller;
      setState(() => _controller = null);
      await c?.dispose();
    }
  }

  Future<void> _startInit() async {
    _initializing = true;
    _failed = false;
    final myGeneration = ++_generation;
    final c = VideoPlayerController.networkUrl(Uri.parse(widget.url));
    try {
      // A hung network request would otherwise freeze this post forever
      // with no feedback — cap it so it fails gracefully instead.
      await c.initialize().timeout(const Duration(seconds: 12));
      await c.setVolume(_globallyMuted ? 0 : 1);
      await c.setLooping(true);
      if (myGeneration != _generation || !mounted || !_isActive) {
        await c.dispose();
      } else {
        await c.play();
        setState(() => _controller = c);
      }
    } catch (_) {
      await c.dispose();
      if (myGeneration == _generation && mounted) setState(() => _failed = true);
    } finally {
      if (myGeneration == _generation) _initializing = false;
    }
  }

  void _toggleMute() {
    setState(() => _globallyMuted = !_globallyMuted);
    _controller?.setVolume(_globallyMuted ? 0 : 1);
  }

  void _toggleControls() {
    _hideControlsTimer?.cancel();
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) {
      _hideControlsTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _controlsVisible = false);
      });
    }
  }

  Future<void> _skip(Duration offset) async {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    final target = c.value.position + offset;
    final clamped = target < Duration.zero
        ? Duration.zero
        : (target > c.value.duration ? c.value.duration : target);
    await c.seekTo(clamped);
    // Re-arm the auto-hide window so a skip doesn't get cut short right
    // after tapping it.
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _controlsVisible = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ready = _controller?.value.isInitialized == true;
    return VisibilityDetector(
      key: ValueKey('post-video-${widget.postId}'),
      onVisibilityChanged: (info) => FeedVideoManager.instance.reportVisibility(widget.postId, info.visibleFraction),
      child: SizedBox(
        width: double.infinity,
        child: AspectRatio(
          aspectRatio: ready ? _controller!.value.aspectRatio : 4 / 5,
          child: GestureDetector(
            onTap: _failed ? _startInit : (ready ? _toggleControls : null),
            child: Stack(
              alignment: Alignment.center,
              fit: StackFit.expand,
              children: [
                Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF2B2B2B), Color(0xFF161616)]),
                  ),
                ),
                if (ready)
                  VideoPlayer(_controller!)
                else if (_initializing)
                  const CircularProgressIndicator(color: Colors.white)
                else
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.35), shape: BoxShape.circle),
                        child: Icon(_failed ? Icons.refresh : Icons.play_arrow_rounded, color: Colors.white, size: 40),
                      ),
                      if (_failed) ...[
                        const SizedBox(height: 6),
                        const Text('Tap to retry', style: TextStyle(color: Colors.white70, fontSize: 12)),
                      ],
                    ],
                  ),
                if (ready)
                  IgnorePointer(
                    ignoring: !_controlsVisible,
                    child: AnimatedOpacity(
                      opacity: _controlsVisible ? 1 : 0,
                      duration: const Duration(milliseconds: 150),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _VideoSkipButton(icon: Icons.replay_5, onTap: () => _skip(const Duration(seconds: -5))),
                          const SizedBox(width: 48),
                          _VideoSkipButton(icon: Icons.forward_5, onTap: () => _skip(const Duration(seconds: 5))),
                        ],
                      ),
                    ),
                  ),
                const Positioned(left: 10, bottom: 10, child: _MediaBadge(label: 'VIDEO', icon: Icons.videocam_outlined)),
                if (ready)
                  Positioned(
                    right: 10,
                    bottom: 10,
                    child: _VideoSkipButton(icon: _globallyMuted ? Icons.volume_off : Icons.volume_up, onTap: _toggleMute),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A small circular icon overlay button used on [_AutoplayVideo] — the
/// rewind-5s / forward-5s reveal-on-tap controls, and the permanently
/// visible mute toggle.
class _VideoSkipButton extends StatelessWidget {
  const _VideoSkipButton({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.4), shape: BoxShape.circle),
          child: Icon(icon, color: Colors.white, size: 26),
        ),
      );
}

/// One tappable app icon in the "Share to" row (WhatsApp, Facebook, X,
/// Telegram, TikTok, Mail, Copy link) — a circular brand-colored tile with
/// a label underneath, matching how every major app's native share sheet
/// presents its quick-share row.
class _ShareAppButton extends StatelessWidget {
  const _ShareAppButton({required this.label, required this.icon, required this.color, required this.onTap});
  final String label;
  final FaIconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(radius: 24, backgroundColor: color.withValues(alpha: 0.12), child: FaIcon(icon, color: color, size: 20)),
              const SizedBox(height: 6),
              Text(label, style: Theme.of(context).textTheme.labelSmall),
            ],
          ),
        ),
      );
}

class _MediaBadge extends StatelessWidget {
  const _MediaBadge({required this.label, required this.icon});
  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(6)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 12, color: Colors.white),
          const SizedBox(width: 4),
          Text(label, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600)),
        ]),
      );
}

class _MediaIconButton extends StatelessWidget {
  const _MediaIconButton({required this.onTap, this.icon, this.loading = false, this.tooltip});
  final VoidCallback onTap;
  final IconData? icon;
  final bool loading;
  final String? tooltip;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.black.withValues(alpha: 0.45),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(7),
            child: loading
                ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Icon(icon, size: 18, color: Colors.white),
          ),
        ),
      );
}

/// Bottom sheet listing the people who liked a post.
class _PeopleSheet extends StatefulWidget {
  const _PeopleSheet({required this.title, required this.fetcher, required this.emptyLabel, required this.emptyIcon});
  final String title;
  final Future<List<RecommendedUser>> Function() fetcher;
  final String emptyLabel;
  final IconData emptyIcon;

  @override
  State<_PeopleSheet> createState() => _PeopleSheetState();
}

class _PeopleSheetState extends State<_PeopleSheet> {
  late Future<List<RecommendedUser>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.fetcher();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(widget.title, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            ),
            Expanded(
              child: FutureBuilder<List<RecommendedUser>>(
                future: _future,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return const EmptyState(icon: Icons.error_outline, title: 'Could not load');
                  }
                  final people = snapshot.data ?? const [];
                  if (people.isEmpty) {
                    return EmptyState(icon: widget.emptyIcon, title: widget.emptyLabel);
                  }
                  return ListView.builder(
                    itemCount: people.length,
                    itemBuilder: (context, index) {
                      final user = people[index];
                      return ListTile(
                        leading: ProfileAvatar(url: user.avatarUrl, radius: 20),
                        title: Text(user.username),
                        onTap: () {
                          Navigator.pop(context);
                          context.push('/user?id=${user.id}');
                        },
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// (icon, tooltip) per post.visibility value — mirrors the label/icon pairs
/// CreatePostScreen offers when the person picks a visibility, so the same
/// meaning is shown consistently on the way in and the way back out.
const Map<String, (IconData, String)> _kVisibilityIcons = {
  'public': (Icons.public, 'Public'),
  'followers': (Icons.group_outlined, 'Followers'),
  'friends': (Icons.people_alt_outlined, 'Close friends'),
  'community': (Icons.diversity_3_outlined, 'Community only'),
  'private': (Icons.lock_outline, 'Only me'),
  'unlisted': (Icons.link_outlined, 'Unlisted'),
};

class _PostHeader extends StatelessWidget {
  final PostModel post;
  final VoidCallback onTapAuthor;
  final VoidCallback onTapMore;
  const _PostHeader({required this.post, required this.onTapAuthor, required this.onTapMore});

  @override
  Widget build(BuildContext context) {
    final outlineStyle = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline);
    final visibilityEntry = _kVisibilityIcons[post.visibility];
    return Row(children: [
      // The avatar duplicates the name link for assistive tech, so it is
      // hidden from the semantics tree; the name below is the labelled button.
      ExcludeSemantics(
        child: GestureDetector(
          onTap: onTapAuthor,
          child: ProfileAvatar(url: post.authorAvatarUrl, radius: 19),
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              button: true,
              label: AppL10n.of(context).postViewProfile(post.authorUsername ?? 'Unknown'),
              excludeSemantics: true,
              onTap: onTapAuthor,
              child: GestureDetector(
                onTap: onTapAuthor,
                child: Text(post.authorUsername ?? 'Unknown', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
              ),
            ),
            Row(children: [
              Text(timeAgo(post.createdAt), style: outlineStyle),
              if (post.editedAt != null) Text(' · Edited', style: outlineStyle),
              if (post.communityId != null) Text(' · community', style: outlineStyle),
              if (post.isPinned) ...[
                const SizedBox(width: 6),
                Icon(Icons.push_pin, size: 12, color: Theme.of(context).colorScheme.primary),
              ],
              if (visibilityEntry != null) ...[
                const SizedBox(width: 4),
                Tooltip(message: visibilityEntry.$2, child: Icon(visibilityEntry.$1, size: 12, color: Theme.of(context).colorScheme.outline)),
              ],
            ]),
          ],
        ),
      ),
      _PostFollowButton(post: post),
      IconButton(onPressed: onTapMore, icon: const Icon(Icons.more_horiz), tooltip: AppL10n.of(context).postMore),
    ]);
  }
}

/// A compact "Follow" pill next to the overflow menu, shown only when the
/// viewer is logged in, isn't the author, and doesn't already follow them
/// — same three conditions ProfileScreen's own Follow/Unfollow toggle
/// uses. Manages its own optimistic state locally (seeded from
/// post.isFollowingAuthor) rather than plumbing follow-state through every
/// feed screen's state management, the same way liked/bookmarked already
/// flow through explicit onLike/onBookmark callbacks from the parent —
/// follow has no such callback today, so this stays self-contained.
class _PostFollowButton extends StatefulWidget {
  final PostModel post;
  const _PostFollowButton({required this.post});

  @override
  State<_PostFollowButton> createState() => _PostFollowButtonState();
}

class _PostFollowButtonState extends State<_PostFollowButton> {
  late bool _following = widget.post.isFollowingAuthor;
  bool _busy = false;

  Future<void> _follow() async {
    final me = SupabaseConfig.currentUserId;
    if (me == null) {
      redirectToLogin(context, redirect: '/', message: 'Please log in or create an account to follow people.');
      return;
    }
    setState(() => _busy = true);
    try {
      await ProfileRepository().follow(widget.post.authorId, me);
      if (mounted) setState(() => _following = true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not follow. Please try again.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = SupabaseConfig.currentUserId;
    if (_following || widget.post.authorId.isEmpty || widget.post.authorId == me) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: OutlinedButton(
        onPressed: _busy ? null : _follow,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          visualDensity: VisualDensity.compact,
        ),
        child: Text(_busy ? '…' : 'Follow'),
      ),
    );
  }
}

/// Post body text, collapsed to 6 lines with a Facebook-style
/// "…See more" toggle that only appears when the text actually overflows
/// that many lines at the rendered width — measured with a TextPainter
/// against MarkdownLiteText's real formatted spans, not a guess based on
/// raw character count, so short multi-paragraph text and long
/// single-line text are both judged by what actually overflows on screen.
class _ExpandableText extends StatefulWidget {
  final String text;
  const _ExpandableText(this.text);

  // No caller needs a different collapsed height today, so this stays a
  // fixed constant rather than an unused optional parameter (which
  // flutter analyze flags as a warning and fails CI). Bump this in place
  // if a shorter/taller collapsed view is ever needed somewhere.
  static const int _collapsedMaxLines = 6;

  @override
  State<_ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<_ExpandableText> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final base = DefaultTextStyle.of(context).style;
    final span = MarkdownLiteText(widget.text).buildTextSpan(base);
    return LayoutBuilder(builder: (context, constraints) {
      final painter = TextPainter(
        text: span,
        maxLines: _ExpandableText._collapsedMaxLines,
        textDirection: ui.TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
      )
        ..layout(maxWidth: constraints.maxWidth);
      final couldCollapse = painter.didExceedMaxLines;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          RichText(
            text: span,
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: _expanded ? null : _ExpandableText._collapsedMaxLines,
            overflow: _expanded ? TextOverflow.visible : TextOverflow.clip,
          ),
          if (couldCollapse)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                child: Text(
                  _expanded ? 'See less' : 'See more',
                  style: TextStyle(color: Theme.of(context).colorScheme.outline, fontWeight: FontWeight.w600),
                ),
              ),
            ),
        ],
      );
    });
  }
}

class _FeelingLocationLine extends StatelessWidget {
  final PostModel post;
  const _FeelingLocationLine({required this.post});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline, fontStyle: FontStyle.italic);
    final linkStyle = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.w600);

    final prefixParts = <String>[];
    if (post.feeling != null && post.feeling!.isNotEmpty) prefixParts.add('is feeling ${post.feeling}');
    if (post.location != null && post.location!.isNotEmpty) prefixParts.add('📍 ${post.location}');

    if (prefixParts.isEmpty && post.mentionedUsernames.isEmpty) return const SizedBox.shrink();

    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (prefixParts.isNotEmpty) Text(prefixParts.join('  ·  '), style: style),
        if (prefixParts.isNotEmpty && post.mentionedUsernames.isNotEmpty) Text('  ·  ', style: style),
        if (post.mentionedUsernames.isNotEmpty) ...[
          Text('with ', style: style),
          for (var i = 0; i < post.mentionedUsernames.length; i++) ...[
            InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: () {
                final id = i < post.mentionedUserIds.length ? post.mentionedUserIds[i] : null;
                if (id != null && id.isNotEmpty) context.push('/user?id=$id');
              },
              child: Text('@${post.mentionedUsernames[i]}', style: linkStyle),
            ),
            if (i != post.mentionedUsernames.length - 1) Text(', ', style: style),
          ],
        ],
      ],
    );
  }
}

class _TagChips extends StatelessWidget {
  final List<String> tags;
  const _TagChips({required this.tags});

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 6,
        runSpacing: -6,
        children: [
          for (final tag in tags)
            ActionChip(
              label: Text('#$tag', style: const TextStyle(fontSize: 12)),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              onPressed: () => context.push('/search?q=${Uri.encodeComponent(tag)}'),
            ),
        ],
      );
}

class _FeedLinkPreview extends StatelessWidget {
  const _FeedLinkPreview({required this.post});
  final PostModel post;

  @override
  Widget build(BuildContext context) {
    final url = post.linkPreviewUrl;
    if (url == null) return const SizedBox.shrink();
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (post.linkPreviewImageUrl != null && post.linkPreviewImageUrl!.isNotEmpty)
              SizedBox(
                width: 84,
                height: 84,
                child: CachedNetworkImage(
                  imageUrl: post.linkPreviewImageUrl!,
                  fit: BoxFit.cover,
                  errorWidget: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (post.linkPreviewSiteName != null)
                      Text(
                        post.linkPreviewSiteName!.toUpperCase(),
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Theme.of(context).colorScheme.outline),
                      ),
                    if (post.linkPreviewTitle != null)
                      Text(post.linkPreviewTitle!, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                    if (post.linkPreviewDescription != null)
                      Text(post.linkPreviewDescription!, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
            ),
            const Padding(padding: EdgeInsets.only(right: 8), child: Icon(Icons.open_in_new, size: 16)),
          ],
        ),
      ),
    );
  }
}
class _QuotedPostCard extends StatelessWidget {
  final QuotedPostPreview quoted;
  const _QuotedPostCard({required this.quoted});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (quoted.removed) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          border: Border.all(color: theme.colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text('Original post is no longer available.', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
      );
    }
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => context.push('/post?id=${quoted.id}'),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          border: Border.all(color: theme.colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ProfileAvatar(url: quoted.authorAvatarUrl, radius: 13),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Flexible(
                      child: Text(
                        quoted.authorUsername ?? 'Unknown',
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text('  ·  ${timeAgo(quoted.createdAt)}', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
                  ]),
                  if (quoted.textContent.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: MarkdownLiteText(quoted.textContent, maxLines: 3, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                    ),
                ],
              ),
            ),
            if (quoted.imageUrl != null) ...[
              const SizedBox(width: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: CachedNetworkImage(imageUrl: quoted.imageUrl!, width: 44, height: 44, fit: BoxFit.cover),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PostActionBar extends StatelessWidget {
  final PostModel post;
  final bool liked;
  final bool bookmarked;
  final VoidCallback onLike;
  final VoidCallback onComment;
  final VoidCallback onBookmark;
  final VoidCallback onShare;
  final VoidCallback onShowLikers;
  final VoidCallback onShowSharers;
  final VoidCallback onShowDownloaders;

  const _PostActionBar({
    required this.post,
    required this.liked,
    required this.bookmarked,
    required this.onLike,
    required this.onComment,
    required this.onBookmark,
    required this.onShare,
    required this.onShowLikers,
    required this.onShowSharers,
    required this.onShowDownloaders,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppL10n.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Wrap (not Row) so the action set reflows instead of overflowing when
        // the user increases text size.
        Expanded(
          child: Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _CountedAction(
                icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                iconColor: liked ? Colors.redAccent : null,
                count: post.likeCount,
                onTapIcon: onLike,
                onTapCount: onShowLikers,
                iconLabel: liked ? l.postUnlike : l.postLike,
                countLabel: '${l.postLikesCount(post.likeCount)}. ${l.postShowLikers}',
                selected: liked,
              ),
              _CountedAction(
                icon: Icons.chat_bubble_outline_rounded,
                count: post.commentCount,
                onTapIcon: onComment,
                onTapCount: onComment,
                iconLabel: l.postComment,
                countLabel: l.postCommentsCount(post.commentCount),
              ),
              if (post.replyCount > 0)
                _CountedAction(
                  icon: Icons.forum_outlined,
                  count: post.replyCount,
                  onTapIcon: () => context.push('/post/replies?id=${post.id}'),
                  onTapCount: () => context.push('/post/replies?id=${post.id}'),
                  iconLabel: l.postReplies,
                  countLabel: l.postRepliesCount(post.replyCount),
                ),
              _CountedAction(
                icon: Icons.send_outlined,
                count: post.shareCount,
                onTapIcon: onShare,
                onTapCount: onShowSharers,
                iconLabel: l.postShare,
                countLabel: '${l.postSharesCount(post.shareCount)}. ${l.postShowSharers}',
              ),
              if (post.downloadCount > 0)
                _CountedAction(
                  icon: Icons.file_download_outlined,
                  count: post.downloadCount,
                  onTapIcon: onShowDownloaders,
                  onTapCount: onShowDownloaders,
                  iconLabel: l.postDownloads,
                  countLabel: '${l.postDownloadsCount(post.downloadCount)}. ${l.postShowDownloaders}',
                ),
            ],
          ),
        ),
        IconButton(
          onPressed: onBookmark,
          icon: Icon(bookmarked ? Icons.bookmark_rounded : Icons.bookmark_border_rounded, color: bookmarked ? theme.colorScheme.primary : null),
          tooltip: bookmarked ? l.postUnsave : l.postSave,
        ),
      ]),
      if (post.viewCount > 0)
        Padding(
          padding: const EdgeInsets.only(left: 6, bottom: 2),
          child: Text(
            '${post.viewCount} ${post.viewCount == 1 ? 'view' : 'views'}',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
        ),
    ]);
  }
}

/// A single feed action rendered as icon + count as one visual unit —
/// tapping the icon performs the action (like/comment/share), tapping the
/// count opens the "who liked/shared" list where that applies. Replaces
/// the old ad-hoc mix of separately-padded InkWells with inconsistent
/// 4px gaps between them.
class _CountedAction extends StatelessWidget {
  const _CountedAction({
    required this.icon,
    required this.count,
    required this.onTapIcon,
    required this.onTapCount,
    this.iconColor,
    this.iconLabel,
    this.countLabel,
    this.selected = false,
  });
  final IconData icon;
  final int count;
  final Color? iconColor;
  final VoidCallback onTapIcon;
  final VoidCallback onTapCount;

  /// Screen-reader names. Without these the icon-only taps are announced as
  /// unlabeled buttons.
  final String? iconLabel;
  final String? countLabel;
  final bool selected;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            selected: selected,
            label: iconLabel,
            excludeSemantics: iconLabel != null,
            onTap: onTapIcon,
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: onTapIcon,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                child: Center(child: Icon(icon, size: 21, color: iconColor)),
              ),
            ),
          ),
          if (count > 0)
            Semantics(
              button: true,
              label: countLabel,
              excludeSemantics: countLabel != null,
              onTap: onTapCount,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: onTapCount,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Center(
                      widthFactor: 1,
                      child: Text('$count', style: Theme.of(context).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w500)),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.message, this.action});

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: Theme.of(context).colorScheme.outline),
              const SizedBox(height: 12),
              Text(title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
              if (message != null) ...[
                const SizedBox(height: 8),
                Text(message!, textAlign: TextAlign.center),
              ],
              if (action != null) ...[
                const SizedBox(height: 16),
                action!,
              ],
            ],
          ),
        ),
      );
}

class ErrorRetryState extends StatelessWidget {
  const ErrorRetryState({super.key, required this.title, required this.message, required this.onRetry});

  final String title;
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.wifi_off_outlined, size: 48, color: Theme.of(context).colorScheme.error),
              const SizedBox(height: 12),
              Text(title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Text(message, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh), label: const Text('Retry')),
            ],
          ),
        ),
      );
}

class SkeletonBox extends StatelessWidget {
  const SkeletonBox({super.key, this.height = 16, this.width = double.infinity});

  final double height;
  final double width;

  @override
  Widget build(BuildContext context) => Container(
        height: height,
        width: width,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(8),
        ),
      );
}

class FeedSkeletonList extends StatelessWidget {
  const FeedSkeletonList({super.key, this.itemCount = 5});

  final int itemCount;

  @override
  Widget build(BuildContext context) => ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: itemCount,
        itemBuilder: (context, index) => const Card(
          child: Padding(
            padding: EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SkeletonBox(width: 120),
                SizedBox(height: 10),
                SkeletonBox(height: 14),
                SizedBox(height: 8),
                SkeletonBox(height: 14, width: 220),
                SizedBox(height: 12),
                SkeletonBox(height: 180),
                SizedBox(height: 12),
                SkeletonBox(height: 24, width: 180),
              ],
            ),
          ),
        ),
      );
}
