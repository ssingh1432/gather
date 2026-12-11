import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/env.dart';
import '../../core/supabase_client.dart';
import '../../shared/models/models.dart';
import '../../shared/services/analytics_service.dart';
import '../../shared/services/media_upload_service.dart';

class FeedRepository {
  SupabaseClient get _c => SupabaseConfig.client;


  Future<List<PostModel>> publicFeed({int page = 0, int pageSize = 20}) async {
    final data = await _c
        .from('posts')
        .select('*, users!posts_author_id_fkey(username), post_media(media_url, media_type)')
        .eq('is_removed', false)
        .eq('publish_status', 'published')
        .isFilter('archived_at', null)
        .order('is_pinned', ascending: false)
        .order('created_at', ascending: false)
        .range(page * pageSize, page * pageSize + pageSize - 1);
    return (data as List).map((e) => PostModel.fromMap(e)).toList();
  }

  /// Posts that reply/quote a given post (the reverse of `replyTo` on a
  /// post) — powers the "N replies" list opened from the feed.
  Future<List<PostModel>> repliesTo(String postId, {int limit = 50}) async {
    final data = await _c
        .from('posts')
        .select('*, users!posts_author_id_fkey(username, profile_photo_url), post_media(media_url, media_type)')
        .eq('reply_to_post_id', postId)
        .eq('is_removed', false)
        .eq('publish_status', 'published')
        .order('created_at', ascending: false)
        .limit(limit);
    return (data as List).map((e) => PostModel.fromMap(e)).toList();
  }

  /// A user's own published posts, newest first — backs the photo/video
  /// grid on their profile.
  Future<List<PostModel>> postsByUser(String userId, {int limit = 30}) async {
    final data = await _c
        .from('posts')
        .select('*, users!posts_author_id_fkey(username, profile_photo_url), post_media(media_url, media_type)')
        .eq('author_id', userId)
        .eq('is_removed', false)
        .eq('publish_status', 'published')
        .isFilter('archived_at', null)
        .order('is_pinned', ascending: false)
        .order('created_at', ascending: false)
        .limit(limit);
    return (data as List).map((e) => PostModel.fromMap(e)).toList();
  }

  Future<List<PostModel>> homeFeed(String userId, {int page = 0, int pageSize = 20}) async {
    final data = await _c.rpc('get_home_feed', params: {
      'user_id': userId,
      'page_size': pageSize,
      'page_offset': page * pageSize,
    });
    return (data as List).map((e) => PostModel.fromMap(e as Map<String, dynamic>)).toList();
  }

  /// Keyset ("cursor") pagination — see migration 036 for why this
  /// replaces OFFSET for the home feed's infinite scroll. Pass null for
  /// all three cursor fields to get the first page; for subsequent pages,
  /// pass the (isPinned, createdAt, id) of the last post from the
  /// previous page (FeedCursor.fromLastPost does this for you).
  Future<List<PostModel>> homeFeedCursor(String userId, {int pageSize = 20, FeedCursor? cursor}) async {
    final data = await _c.rpc('get_home_feed_cursor', params: {
      'user_id': userId,
      'page_size': pageSize,
      'cursor_is_pinned': cursor?.isPinned,
      'cursor_created_at': cursor?.createdAt.toUtc().toIso8601String(),
      'cursor_id': cursor?.id,
    });
    return (data as List).map((e) => PostModel.fromMap(e as Map<String, dynamic>)).toList();
  }

  Future<PostModel> getPost(String postId) async {
    final data = await _c
        .from('posts')
        .select('*, users!posts_author_id_fkey(username, profile_photo_url), post_media(media_url, media_type)')
        .eq('id', postId)
        .eq('is_removed', false)
        .eq('publish_status', 'published')
        .single();

    final likeCount = await _c.from('post_likes').count(CountOption.exact).eq('post_id', postId);
    final commentCount = await _c.from('post_comments').count(CountOption.exact).eq('post_id', postId);

    final merged = <String, dynamic>{
      ...data,
      'like_count': likeCount,
      'comment_count': commentCount,
    };

    final replyToId = data['reply_to_post_id'];
    if (replyToId != null) {
      final quoted = await _c
          .from('posts')
          .select('id, text_content, created_at, is_removed, users!posts_author_id_fkey(username, profile_photo_url), post_media(media_url, media_type)')
          .eq('id', replyToId)
          .maybeSingle();
      if (quoted == null || quoted['is_removed'] == true) {
        merged['reply_to_removed'] = true;
      } else {
        final quotedMedia = quoted['post_media'] as List?;
        final quotedAuthor = quoted['users'] as Map<String, dynamic>?;
        merged['reply_to_author_username'] = quotedAuthor?['username'];
        merged['reply_to_author_avatar_url'] = quotedAuthor?['profile_photo_url'];
        merged['reply_to_text_content'] = quoted['text_content'];
        merged['reply_to_image_url'] = (quotedMedia != null && quotedMedia.isNotEmpty) ? quotedMedia.first['media_url'] : null;
        merged['reply_to_created_at'] = quoted['created_at'];
        merged['reply_to_removed'] = false;
      }
    }

    return PostModel.fromMap(merged);
  }

  Future<List<CommentModel>> comments(String postId) async {
    final data = await _c
        .from('post_comments')
        .select('*, users!post_comments_user_id_fkey(username, profile_photo_url)')
        .eq('post_id', postId)
        .order('created_at');
    return (data as List).map((e) => CommentModel.fromMap(e as Map<String, dynamic>)).toList();
  }

  /// Hides or unhides a comment on one of the caller's own posts. Hidden
  /// comments stay visible to the post owner and to their own author, but
  /// disappear for everyone else — enforced server-side regardless of what
  /// gets sent here.
  Future<void> setCommentHidden(String commentId, bool hidden) =>
      _c.rpc('set_comment_hidden', params: {'p_comment_id': commentId, 'p_hidden': hidden});

  Future<void> addComment(String postId, String userId, String content, {String? parentCommentId}) async {
    await _c.from('post_comments').insert({
      'post_id': postId,
      'user_id': userId,
      'content': content,
      if (parentCommentId != null) 'parent_comment_id': parentCommentId,
    });
    AnalyticsService.instance.commentCreated(postId: postId);
  }

  /// Logs a share (system share sheet / copy link) so the post's share
  /// counter goes up in the same "loop" way likes and comments do.
  Future<void> sharePost(String postId, String userId, {String target = 'external'}) async {
    await _c.from('post_shares').insert({'post_id': postId, 'user_id': userId, 'target': target});
    AnalyticsService.instance.firstActionCompleted(action: 'post_shared');
  }

  Future<List<PostModel>> communityFeed(String communityId, {String? userId, int page = 0, int pageSize = 20}) async {
    final data = await _c.rpc('get_community_feed', params: {
      'community_id': communityId,
      'user_id': userId,
      'page_size': pageSize,
      'page_offset': page * pageSize,
    });
    return (data as List).map((e) => PostModel.fromMap(e as Map<String, dynamic>)).toList();
  }

  Future<Set<String>> likedPostIds(String userId, List<String> postIds) async {
    if (postIds.isEmpty) return {};
    final data = await _c.from('post_likes').select('post_id').eq('user_id', userId).inFilter('post_id', postIds);
    return (data as List).map((e) => e['post_id'].toString()).toSet();
  }

  Future<Set<String>> bookmarkedPostIds(String userId, List<String> postIds) async {
    if (postIds.isEmpty) return {};
    final data = await _c.from('bookmarks').select('post_id').eq('user_id', userId).inFilter('post_id', postIds);
    return (data as List).map((e) => e['post_id'].toString()).toSet();
  }

  Future<void> likePost(String postId, String userId) => _c.from('post_likes').upsert({'post_id': postId, 'user_id': userId});
  Future<void> unlikePost(String postId, String userId) => _c.from('post_likes').delete().match({'post_id': postId, 'user_id': userId});
  Future<void> bookmarkPost(String postId, String userId) => _c.from('bookmarks').upsert({'post_id': postId, 'user_id': userId});
  Future<void> unbookmarkPost(String postId, String userId) => _c.from('bookmarks').delete().match({'post_id': postId, 'user_id': userId});

  /// Who liked this post — powers the "liked by" list opened from the like
  /// count. Newest like first.
  Future<List<RecommendedUser>> likersOf(String postId, {int limit = 50}) async {
    final data = await _c
        .from('post_likes')
        .select('user_id, created_at, users!post_likes_user_id_fkey(id, username, profile_photo_url)')
        .eq('post_id', postId)
        .order('created_at', ascending: false)
        .limit(limit);
    return (data as List)
        .map((row) => row['users'])
        .whereType<Map<String, dynamic>>()
        .map(RecommendedUser.fromMap)
        .toList();
  }

  Future<List<RecommendedUser>> sharersOf(String postId, {int limit = 50}) async {
    final data = await _c
        .from('post_shares')
        .select('user_id, created_at, users!post_shares_user_id_fkey(id, username, profile_photo_url)')
        .eq('post_id', postId)
        .order('created_at', ascending: false)
        .limit(limit);
    return (data as List)
        .map((row) => row['users'])
        .whereType<Map<String, dynamic>>()
        .map(RecommendedUser.fromMap)
        .toList();
  }

  Future<List<RecommendedUser>> downloadersOf(String postId, {int limit = 50}) async {
    final data = await _c
        .from('post_downloads')
        .select('user_id, created_at, users!post_downloads_user_id_fkey(id, username, profile_photo_url)')
        .eq('post_id', postId)
        .order('created_at', ascending: false)
        .limit(limit);
    return (data as List)
        .map((row) => row['users'])
        .whereType<Map<String, dynamic>>()
        .map(RecommendedUser.fromMap)
        .toList();
  }
}

/// Backs the community/"page" feature: creation, discovery, membership,
/// roles (owner/admin/moderator/member), private-community join requests,
/// and community management (edit info, member list, delete). Role
/// enforcement and the private-community feed gate live in the database
/// (migration 049) — this repository is a thin, un-privileged client on top
/// of that, so it can't be used to bypass anything RLS/the RPCs wouldn't
/// already allow.
class CommunityRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  Future<List<Map<String, dynamic>>> listCommunities([String query = '']) async {
    var req = _c.from('communities').select();
    if (query.isNotEmpty) req = req.ilike('name', '%$query%');
    final data = await req.order('member_count', ascending: false).order('name');
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<Map<String, dynamic>?> getCommunity(String communityId) async =>
      await _c.from('communities').select().eq('id', communityId).maybeSingle();

  /// Communities the current user belongs to, most recently joined first —
  /// powers a "My communities" tab/section.
  Future<List<Map<String, dynamic>>> listMyCommunities(String userId) async {
    final rows = await _c
        .from('community_memberships')
        .select('role, created_at, communities(*)')
        .eq('user_id', userId)
        .order('created_at', ascending: false);
    return (rows as List)
        .map((e) => {...(e['communities'] as Map<String, dynamic>), 'my_role': e['role']})
        .toList();
  }

  Future<bool> isJoined(String communityId, String userId) async =>
      (await _c.from('community_memberships').select('community_id').match({'community_id': communityId, 'user_id': userId}).maybeSingle()) != null;

  Future<Map<String, bool>> joinedStates(List<String> communityIds, String userId) async {
    if (communityIds.isEmpty) return {};
    final rows = await _c.from('community_memberships').select('community_id').eq('user_id', userId).inFilter('community_id', communityIds);
    final joined = (rows as List).map((e) => e['community_id'].toString()).toSet();
    return {for (final id in communityIds) id: joined.contains(id)};
  }

  /// Current user's role in a community, or null if they're not a member.
  Future<String?> myRole(String communityId, String userId) async {
    final row = await _c.from('community_memberships').select('role').match({'community_id': communityId, 'user_id': userId}).maybeSingle();
    return row?['role'] as String?;
  }

  /// Creates the community. The DB trigger `trg_community_created_owner`
  /// (migration 049) adds the creator as `owner` automatically — no
  /// separate `joinCommunity` call is needed (and calling it afterwards
  /// would incorrectly overwrite that role, so don't).
  Future<Map<String, dynamic>> createCommunity(Map<String, dynamic> payload) async =>
      await _c.from('communities').insert(payload).select().single();

  Future<void> updateCommunity(String communityId, Map<String, dynamic> patch) async {
    await _c.from('communities').update(patch).eq('id', communityId);
  }

  /// Owner (or site admin/mod) only — enforced server-side by
  /// `delete_community`, which also detaches any drafts/scheduled posts
  /// that still reference this community before removing it.
  Future<void> deleteCommunity(String communityId) async {
    await _c.rpc('delete_community', params: {'p_community_id': communityId});
  }

  /// Joins a public community immediately, or files a join request for a
  /// private one. Returns 'joined', 'requested', or 'already_member'.
  Future<String> requestJoin(String communityId, {String? message}) async {
    final result = await _c.rpc('request_join_community', params: {'p_community_id': communityId, 'p_message': message});
    if (result == 'joined') {
      AnalyticsService.instance.communityJoined(communityId: communityId);
    }
    return result as String;
  }

  /// Legacy direct-join helper, kept only for public communities where the
  /// caller already knows visibility == public. Prefer [requestJoin], which
  /// handles both public and private correctly.
  Future<void> joinCommunity(String communityId, String userId) async {
    await _c.from('community_memberships').upsert({'community_id': communityId, 'user_id': userId});
    AnalyticsService.instance.communityJoined(communityId: communityId);
  }

  Future<void> leaveCommunity(String communityId, String userId) =>
      _c.from('community_memberships').delete().match({'community_id': communityId, 'user_id': userId});

  /// Members visible to the caller: any fellow member can see the roster
  /// (migration 049 fixed the RLS gap that previously hid it), ordered so
  /// owner/admin/moderator show first.
  Future<List<Map<String, dynamic>>> listMembers(String communityId) async {
    final rows = await _c
        .from('community_memberships')
        .select('user_id, role, created_at, users(username, display_name, profile_photo_url)')
        .eq('community_id', communityId);
    final list = (rows as List).cast<Map<String, dynamic>>();
    const order = {'owner': 0, 'admin': 1, 'moderator': 2, 'member': 3};
    list.sort((a, b) => (order[a['role']] ?? 9).compareTo(order[b['role']] ?? 9));
    return list;
  }

  Future<void> setMemberRole(String communityId, String userId, String role) async {
    await _c.rpc('set_community_member_role', params: {'p_community_id': communityId, 'p_user_id': userId, 'p_role': role});
  }

  Future<void> removeMember(String communityId, String userId) async {
    await _c.rpc('remove_community_member', params: {'p_community_id': communityId, 'p_user_id': userId});
  }

  /// Pending join requests for a private community — only visible to that
  /// community's owner/admin/moderator (or a site admin/mod), per RLS.
  Future<List<Map<String, dynamic>>> listJoinRequests(String communityId) async {
    final rows = await _c
        .from('community_join_requests')
        .select('id, user_id, message, created_at, users(username, display_name, profile_photo_url)')
        .eq('community_id', communityId)
        .eq('status', 'pending')
        .order('created_at');
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<void> decideJoinRequest(String requestId, bool approve) async {
    await _c.rpc('decide_community_join_request', params: {'p_request_id': requestId, 'p_approve': approve});
  }

  // -- Categories / tags (migration 055) --------------------------------
  Future<List<Map<String, dynamic>>> listCategoryOptions() async {
    final rows = await _c.from('community_categories').select('id, name, slug').order('name');
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Autocomplete source for the tag input — existing tags matching what's
  /// typed so far, so people converge on shared tags instead of near-duplicates.
  Future<List<Map<String, dynamic>>> searchTagOptions(String query) async {
    var req = _c.from('community_tags').select('id, name, slug');
    if (query.trim().isNotEmpty) req = req.ilike('name', '%${query.trim()}%');
    final rows = await req.order('name').limit(20);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<String>> getCommunityTags(String communityId) async {
    final rows = await _c
        .from('community_tag_assignments')
        .select('community_tags(name)')
        .eq('community_id', communityId);
    return (rows as List).map((r) => (r['community_tags'] as Map)['name'] as String).toList();
  }

  Future<void> setCommunityTags(String communityId, List<String> tagNames) async {
    await _c.rpc('set_community_tags', params: {'p_community_id': communityId, 'p_tag_names': tagNames});
  }

  Future<void> setCommunityCategory(String communityId, String categoryName) async {
    await _c.rpc('set_community_category', params: {'p_community_id': communityId, 'p_category_name': categoryName});
  }

  /// Communities list with optional category/tag filtering, for the
  /// discovery screen's filter chips.
  Future<List<Map<String, dynamic>>> listCommunitiesFiltered({String query = '', String? categoryId, String? tagId, bool verifiedOnly = false}) async {
    if (tagId != null) {
      // Filter via the join table, then hydrate full community rows.
      final tagged = await _c.from('community_tag_assignments').select('community_id').eq('tag_id', tagId);
      final ids = (tagged as List).map((r) => r['community_id'].toString()).toList();
      if (ids.isEmpty) return [];
      var req = _c.from('communities').select().inFilter('id', ids);
      if (query.isNotEmpty) req = req.ilike('name', '%$query%');
      if (categoryId != null) req = req.eq('category_id', categoryId);
      if (verifiedOnly) req = req.eq('is_verified', true);
      final data = await req.order('member_count', ascending: false).order('name');
      return (data as List).cast<Map<String, dynamic>>();
    }
    var req = _c.from('communities').select();
    if (query.isNotEmpty) req = req.ilike('name', '%$query%');
    if (categoryId != null) req = req.eq('category_id', categoryId);
    if (verifiedOnly) req = req.eq('is_verified', true);
    final data = await req.order('member_count', ascending: false).order('name');
    return (data as List).cast<Map<String, dynamic>>();
  }

  // -- Discovery (Step 12, migration 063) --------------------------------

  /// Typo-tolerant search across name + description (pg_trgm), falls back
  /// to substring match. Prefer this over the plain ilike in
  /// [listCommunitiesFiltered] when the user is typing a free-text query.
  Future<List<Map<String, dynamic>>> searchCommunities(String query, {int limit = 20}) async {
    final rows = await _c.rpc('search_communities', params: {'p_query': query, 'result_limit': limit});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Trending by recent post + join velocity (last [daysBack] days), not
  /// just raw member_count.
  Future<List<Map<String, dynamic>>> trendingCommunities({int daysBack = 7, int limit = 20}) async {
    final rows = await _c.rpc('trending_communities', params: {'days_back': daysBack, 'result_limit': limit});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Personalized suggestions based on categories shared with communities
  /// the user already belongs to. RLS-filtered automatically (SECURITY
  /// INVOKER RPC) so private communities the caller can't see never appear.
  Future<List<Map<String, dynamic>>> suggestedCommunities(String userId, {int limit = 10}) async {
    final rows = await _c.rpc('suggested_communities_for_user', params: {'p_user_id': userId, 'result_limit': limit});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Public, not-already-joined communities for the home feed's
  /// "Suggested for you" groups row. Explicitly filters to
  /// visibility='public' — belt-and-suspenders on top of RLS (which
  /// already hides secret communities from non-members) since this row
  /// is specifically meant to only ever surface joinable, public groups.
  Future<List<SuggestedCommunity>> suggestedCommunitiesForFeed(String userId, {int limit = 10}) async {
    final joinedRows = await _c.from('community_memberships').select('community_id').eq('user_id', userId);
    final joinedIds = (joinedRows as List).map((r) => r['community_id'].toString()).toSet();

    var query = _c.from('communities').select('id, name, image_url, member_count').eq('visibility', 'public');
    if (joinedIds.isNotEmpty) {
      query = query.not('id', 'in', '(${joinedIds.join(',')})');
    }
    final data = await query.order('member_count', ascending: false).limit(limit * 2);
    final communities = (data as List).map((e) => SuggestedCommunity.fromMap(e as Map<String, dynamic>)).toList()..shuffle();
    return communities.take(limit).toList();
  }

  Future<List<Map<String, dynamic>>> recentlyActiveCommunities({int limit = 20}) async {
    final rows = await _c.from('communities').select().order('last_activity_at', ascending: false).limit(limit);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Nearby communities within [radiusKm] of a point — future-ready; no
  /// community currently has latitude/longitude set, so this returns an
  /// empty list today, but the RPC and columns are in place for when
  /// location-based discovery ships.
  Future<List<Map<String, dynamic>>> nearbyCommunities(double lat, double lng, {double radiusKm = 50, int limit = 20}) async {
    final rows = await _c.rpc('nearby_communities', params: {
      'p_lat': lat,
      'p_lng': lng,
      'p_radius_km': radiusKm,
      'result_limit': limit,
    });
    return (rows as List).map((r) => {...(r['community'] as Map<String, dynamic>), 'distance_km': r['distance_km']}).toList();
  }

  // -- Creation/type/home/moderation gap-fill (migration 057) -----------
  Future<bool> isCommunityNameAvailable(String name) async {
    final result = await _c.rpc('is_community_name_available', params: {'p_name': name});
    return result as bool? ?? true;
  }

  Future<void> setCommunityPostingPermission(String communityId, String permission) async {
    await _c.rpc('set_community_posting_permission', params: {'p_community_id': communityId, 'p_permission': permission});
  }

  Future<void> setCommunityAnnouncement(String communityId, String? postId) async {
    await _c.rpc('set_community_announcement', params: {'p_community_id': communityId, 'p_post_id': postId});
  }

  Future<Map<String, dynamic>> getCommunityActivitySummary(String communityId) async {
    final result = await _c.rpc('get_community_activity_summary', params: {'p_community_id': communityId});
    return Map<String, dynamic>.from(result as Map);
  }

  Future<String> addCommunityKeywordFilter(String communityId, String keyword, {String category = 'other', String severity = 'flag'}) async {
    final id = await _c.rpc('add_community_keyword_filter', params: {
      'p_community_id': communityId,
      'p_keyword': keyword,
      'p_category': category,
      'p_severity': severity,
    });
    return id as String;
  }

  Future<List<Map<String, dynamic>>> listCommunityKeywordFilters(String communityId) async {
    final rows = await _c.from('keyword_filters').select().eq('community_id', communityId).order('created_at', ascending: false);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<void> deleteCommunityKeywordFilter(String filterId) async {
    await _c.from('keyword_filters').delete().eq('id', filterId);
  }

  Future<String> addCommunityModeratorNote(String communityId, {String? targetUserId, String? targetPostId, required String note}) async {
    final id = await _c.rpc('add_community_moderator_note', params: {
      'p_community_id': communityId,
      'p_target_type': targetUserId != null ? 'user' : 'post',
      'p_target_user_id': targetUserId,
      'p_target_post_id': targetPostId,
      'p_note': note,
    });
    return id as String;
  }

  Future<List<Map<String, dynamic>>> listCommunityModeratorNotes(String communityId, {String? targetUserId}) async {
    var req = _c
        .from('community_moderator_notes')
        .select('id, moderator_id, target_type, target_user_id, target_post_id, note, created_at, '
            'moderator:users!community_moderator_notes_moderator_id_fkey(username)')
        .eq('community_id', communityId);
    if (targetUserId != null) req = req.eq('target_user_id', targetUserId);
    final rows = await req.order('created_at', ascending: false);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<String> uploadIcon(String communityId, XFile image) async =>
      MediaUploadService().uploadCommunityImage(communityId: communityId, image: image, kind: CommunityImageKind.icon);

  Future<String> uploadBanner(String communityId, XFile image) async =>
      MediaUploadService().uploadCommunityImage(communityId: communityId, image: image, kind: CommunityImageKind.banner);

  // -- Permissions (migration 052) ------------------------------------
  /// Does the current user hold `permissionKey` in this community, per the
  /// role/permission-override system in migration 052? Prefer this over
  /// hardcoded role checks for anything gated by manage_bans, manage_posts,
  /// manage_reports, etc. — it respects per-community overrides.
  Future<bool> hasPermission(String communityId, String permissionKey) async {
    final result = await _c.rpc('current_user_community_permission', params: {
      'p_community_id': communityId,
      'p_permission_key': permissionKey,
    });
    return result as bool? ?? false;
  }

  // -- Bans / warnings / audit log (migration 053) ---------------------
  /// Active bans for a community (already-lifted or expired bans are
  /// excluded server-side isn't enforced by RLS alone here, so filter
  /// expiry client-side too since `lifted_at is null` doesn't account for
  /// natural expiry).
  Future<List<Map<String, dynamic>>> listActiveBans(String communityId) async {
    final rows = await _c
        .from('community_bans')
        .select('id, user_id, reason, expires_at, created_at, banned_by, users!community_bans_user_id_fkey(username, display_name, profile_photo_url)')
        .eq('community_id', communityId)
        .filter('lifted_at', 'is', null)
        .order('created_at', ascending: false);
    final now = DateTime.now();
    return (rows as List).cast<Map<String, dynamic>>().where((b) {
      final expires = b['expires_at'] as String?;
      return expires == null || DateTime.parse(expires).isAfter(now);
    }).toList();
  }

  Future<void> banMember(String communityId, String userId, {String? reason, DateTime? expiresAt}) async {
    await _c.rpc('ban_community_member', params: {
      'p_community_id': communityId,
      'p_user_id': userId,
      'p_reason': reason,
      'p_expires_at': expiresAt?.toIso8601String(),
    });
  }

  Future<void> unbanMember(String communityId, String userId) async {
    await _c.rpc('unban_community_member', params: {'p_community_id': communityId, 'p_user_id': userId});
  }

  Future<void> warnMember(String communityId, String userId, String reason) async {
    await _c.rpc('warn_community_member', params: {'p_community_id': communityId, 'p_user_id': userId, 'p_reason': reason});
  }

  Future<void> acknowledgeWarning(String warningId) async {
    await _c.rpc('acknowledge_community_warning', params: {'p_warning_id': warningId});
  }

  /// Warnings a member has received in this community, most recent first.
  Future<List<Map<String, dynamic>>> listWarnings(String communityId, String userId) async {
    final rows = await _c
        .from('community_warnings')
        .select('id, reason, acknowledged_at, created_at, warned_by')
        .eq('community_id', communityId)
        .eq('user_id', userId)
        .order('created_at', ascending: false);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// This user's own unacknowledged warnings across all their communities —
  /// powers a "you have a warning" banner if wired up outside this screen.
  Future<List<Map<String, dynamic>>> myUnacknowledgedWarnings(String userId) async {
    final rows = await _c
        .from('community_warnings')
        .select('id, community_id, reason, created_at, communities(name)')
        .eq('user_id', userId)
        .filter('acknowledged_at', 'is', null)
        .order('created_at', ascending: false);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Moderation history for a community — role changes, removals, bans,
  /// unbans, warnings, permission overrides, settings changes. Requires
  /// manage_bans or manage_reports (enforced server-side by RLS).
  // -- Community-scoped moderation queue (migration 058) ------------------
  Future<List<Map<String, dynamic>>> getCommunityReportQueue(String communityId, {String? status = 'open'}) async {
    final rows = await _c.rpc('get_community_report_queue', params: {'p_community_id': communityId, 'p_status': status});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<void> resolveCommunityReport(String reportId, {String? note}) async {
    await _c.rpc('resolve_community_report', params: {'p_report_id': reportId, 'p_note': note});
  }

  Future<void> dismissCommunityReport(String reportId, {String? note}) async {
    await _c.rpc('dismiss_community_report', params: {'p_report_id': reportId, 'p_note': note});
  }

  Future<void> removePostViaCommunityReport(String reportId, {String? note}) async {
    await _c.rpc('remove_post_via_community_report', params: {'p_report_id': reportId, 'p_note': note});
  }

  Future<String?> getPostPreview(String postId) async {
    final row = await _c.from('posts').select('text_content').eq('id', postId).maybeSingle();
    return row?['text_content'] as String?;
  }

  Future<List<Map<String, dynamic>>> listRecentCommunityPosts(String communityId, {int limit = 20}) async {
    final rows = await _c
        .from('posts')
        .select('id, text_content, created_at')
        .eq('community_id', communityId)
        .eq('is_removed', false)
        .order('created_at', ascending: false)
        .limit(limit);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> listAuditLog(String communityId, {int limit = 50}) async {
    final rows = await _c
        .from('community_audit_logs')
        .select('id, actor_id, action, target_user_id, metadata, created_at, '
            'actor:users!community_audit_logs_actor_id_fkey(username, display_name), '
            'target:users!community_audit_logs_target_user_id_fkey(username, display_name)')
        .eq('community_id', communityId)
        .order('created_at', ascending: false)
        .limit(limit);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  // -- Invites (migration 054a/054b) ------------------------------------
  Future<String> inviteUserByUsername(String communityId, String username) async {
    final id = await _c.rpc('invite_user_to_community', params: {
      'p_community_id': communityId,
      'p_username': username,
    });
    return id as String;
  }

  Future<void> acceptInvite(String inviteId) async {
    await _c.rpc('accept_community_invite', params: {'p_invite_id': inviteId});
  }

  /// Also used to decline an invite you received (an invited user revoking
  /// their own not-yet-accepted invite is allowed by the RPC).
  Future<void> revokeInvite(String inviteId) async {
    await _c.rpc('revoke_community_invite', params: {'p_invite_id': inviteId});
  }

  Future<String> createInviteLink(String communityId, {int? maxUses, DateTime? expiresAt}) async {
    final code = await _c.rpc('create_community_invite_link', params: {
      'p_community_id': communityId,
      'p_max_uses': maxUses,
      'p_expires_at': expiresAt?.toIso8601String(),
    });
    return code as String;
  }

  /// Returns {'result': 'joined' | 'already_member', 'community_id': ...}.
  Future<Map<String, dynamic>> redeemInviteCode(String code) async {
    final result = await _c.rpc('redeem_community_invite_code', params: {'p_code': code.trim().toUpperCase()});
    return Map<String, dynamic>.from(result as Map);
  }

  /// Pending direct invites + non-revoked, non-expired links for a
  /// community, for the "Manage invites" view (manage_members required,
  /// enforced by RLS on community_invites).
  Future<List<Map<String, dynamic>>> listCommunityInvites(String communityId) async {
    final rows = await _c
        .from('community_invites')
        .select('id, invite_type, code, invited_user_id, max_uses, use_count, expires_at, accepted_at, created_at, '
            'invited_user:users!community_invites_invited_user_id_fkey(username, display_name)')
        .eq('community_id', communityId)
        .filter('revoked_at', 'is', null)
        .order('created_at', ascending: false);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  // ---------------------------------------------------------------------
  // Community chat (Step 10, migration 059)
  // ---------------------------------------------------------------------

  /// Cursor-paginated message fetch via `get_community_chat_messages`.
  /// Pass [before] as the oldest message currently loaded to fetch the
  /// next page further back in history; leave null for the initial load
  /// (most recent [limit] messages).
  Future<List<ChatMessageModel>> fetchChatMessages(
    String communityId, {
    DateTime? before,
    int limit = 40,
    bool pinnedOnly = false,
  }) async {
    final rows = await _c.rpc('get_community_chat_messages', params: {
      'p_community_id': communityId,
      'p_before': before?.toIso8601String(),
      'p_limit': limit,
      'p_pinned_only': pinnedOnly,
    });
    return (rows as List).map((r) => ChatMessageModel.fromMap(r as Map<String, dynamic>)).toList();
  }

  /// Sends a text (and/or already-uploaded media) chat message. Pass
  /// [mediaAttachments] as `{media_url (storage path), media_type, file_name,
  /// file_size_bytes}` maps — upload each file first via
  /// `MediaUploadService.uploadChatImage/Video/Document`, then call this once
  /// with all of them attached to the new message row.
  ///
  /// [isAnnouncement] requires the `manage_chat` permission — RLS rejects
  /// the insert outright for anyone without it, so this is a genuine
  /// server-side gate, not just a UI toggle.
  Future<String> sendChatMessage({
    required String communityId,
    required String senderId,
    String? content,
    String? replyToId,
    bool isAnnouncement = false,
    List<Map<String, dynamic>> mediaAttachments = const [],
  }) async {
    final inserted = await _c
        .from('community_chat_messages')
        .insert({
          'community_id': communityId,
          'sender_id': senderId,
          'content': content,
          'reply_to_id': replyToId,
          'is_announcement': isAnnouncement,
        })
        .select('id')
        .single();
    final messageId = inserted['id'] as String;

    if (mediaAttachments.isNotEmpty) {
      await _c.from('community_chat_message_media').insert([
        for (var i = 0; i < mediaAttachments.length; i++) {...mediaAttachments[i], 'message_id': messageId, 'position': i},
      ]);
    }
    return messageId;
  }

  /// Sender-only edit of a message's own content (RLS: chat_messages_update_own).
  Future<void> editChatMessage(String messageId, String newContent) async {
    await _c.from('community_chat_messages').update({
      'content': newContent,
      'edited_at': DateTime.now().toIso8601String(),
    }).eq('id', messageId);
  }

  /// Soft-deletes a message — either the sender deleting their own, or a
  /// moderator (manage_chat) deleting someone else's. Both paths are RLS
  /// policies; this call doesn't need to know which one applies.
  Future<void> deleteChatMessage(String messageId, String deletedBy) async {
    await _c.from('community_chat_messages').update({
      'is_deleted': true,
      'deleted_by': deletedBy,
      'deleted_at': DateTime.now().toIso8601String(),
      'content': null,
    }).eq('id', messageId);
  }

  /// Pin/unpin — requires manage_chat (RLS: chat_messages_update_moderate).
  Future<void> setChatMessagePinned(String messageId, bool pinned, {required String actorId}) async {
    await _c.from('community_chat_messages').update({
      'is_pinned': pinned,
      'pinned_by': pinned ? actorId : null,
      'pinned_at': pinned ? DateTime.now().toIso8601String() : null,
    }).eq('id', messageId);
  }

  Future<int> getChatUnreadCount(String communityId) async {
    final result = await _c.rpc('get_community_chat_unread_count', params: {'p_community_id': communityId});
    return (result as num).toInt();
  }

  Future<void> markChatRead(String communityId, {String? lastMessageId}) async {
    await _c.rpc('mark_community_chat_read', params: {
      'p_community_id': communityId,
      'p_last_message_id': lastMessageId,
    });
  }

  // -- Events (Step 11, migration 061/062) -----------------------------
  // Community-native events (no attached post required). Non-recurring
  // events get exactly one auto-created row in event_occurrences (DB
  // trigger); recurring events have their occurrences expanded client-side
  // (see EventRecurrence) and bulk-inserted via addRecurringOccurrences.
  // RLS enforces manage_events for anything beyond a user's own RSVP.

  /// Creates a community-native event (no post attached). Returns the new
  /// event id. If [isRecurring] is true, call [addRecurringOccurrences]
  /// afterward with the expanded dates — this only creates the event shell
  /// plus a first occurrence matching [startsAt]/[endsAt] when not recurring.
  Future<String> createCommunityEvent({
    required String communityId,
    required String title,
    String? description,
    required DateTime startsAt,
    DateTime? endsAt,
    String timezone = 'Asia/Kathmandu',
    String? locationText,
    double? locationLat,
    double? locationLng,
    String? onlineUrl,
    bool isRecurring = false,
    String? recurrenceRule,
    DateTime? recurrenceEndAt,
    int? maxAttendees,
  }) async {
    final row = await _c
        .from('events')
        .insert({
          'community_id': communityId,
          'title': title,
          'description': description,
          'starts_at': startsAt.toIso8601String(),
          'ends_at': endsAt?.toIso8601String(),
          'timezone': timezone,
          'location_text': locationText,
          'location_lat': locationLat,
          'location_lng': locationLng,
          'online_url': onlineUrl,
          'is_recurring': isRecurring,
          'recurrence_rule': recurrenceRule,
          'recurrence_end_at': recurrenceEndAt?.toIso8601String(),
          'max_attendees': maxAttendees,
        })
        .select('id')
        .single();
    return row['id'] as String;
  }

  Future<void> updateCommunityEvent(String eventId, Map<String, dynamic> patch) async {
    await _c.from('events').update(patch).eq('id', eventId);
  }

  /// Soft-cancels an event (and, implicitly via query filters, all of its
  /// future occurrences) without deleting history/RSVPs.
  Future<void> cancelCommunityEvent(String eventId) async {
    await _c.from('events').update({'status': 'cancelled'}).eq('id', eventId);
  }

  Future<String> uploadEventCover(String communityId, String eventId, XFile image) async =>
      MediaUploadService().uploadEventCover(communityId: communityId, eventId: eventId, image: image);

  /// Bulk-inserts expanded occurrence dates for a recurring event. Pass the
  /// concrete dates computed client-side (e.g. via the `rrule` package) from
  /// the event's recurrence_rule — Postgres never parses RRULE syntax itself.
  Future<void> addRecurringOccurrences(String eventId, List<DateTime> occurrenceStarts, {Duration? duration}) async {
    if (occurrenceStarts.isEmpty) return;
    final rows = occurrenceStarts
        .map((start) => {
              'event_id': eventId,
              'starts_at': start.toIso8601String(),
              'ends_at': duration == null ? null : start.add(duration).toIso8601String(),
            })
        .toList();
    await _c.from('event_occurrences').upsert(rows, onConflict: 'event_id,starts_at');
  }

  Future<void> cancelOccurrence(String occurrenceId, {String? reason}) async {
    await _c.from('event_occurrences').update({'is_cancelled': true, 'cancelled_reason': reason}).eq('id', occurrenceId);
  }

  /// Lists upcoming occurrences for a community's calendar, joined with
  /// their parent event and this user's own RSVP status (if any).
  Future<List<Map<String, dynamic>>> listCommunityUpcomingEvents(
    String communityId, {
    DateTime? from,
    DateTime? to,
    int limit = 50,
  }) async {
    final start = (from ?? DateTime.now()).toIso8601String();
    var req = _c
        .from('event_occurrences')
        .select('id, starts_at, ends_at, is_cancelled, title_override, description_override, location_override, '
            'events!inner(id, title, description, location_text, online_url, cover_image_url, is_recurring, status, community_id, max_attendees)')
        .eq('events.community_id', communityId)
        .eq('events.status', 'active')
        .eq('is_cancelled', false)
        .gte('starts_at', start);
    if (to != null) req = req.lte('starts_at', to.toIso8601String());
    final rows = await req.order('starts_at').limit(limit);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<Map<String, dynamic>?> getOccurrence(String occurrenceId) async => await _c
      .from('event_occurrences')
      .select('*, events(*)')
      .eq('id', occurrenceId)
      .maybeSingle();

  /// Upserts the current user's RSVP for a single occurrence.
  /// [reminderMinutesBefore] controls this user's own lead time for the
  /// event_reminder notification (default 60 = 1 hour before).
  Future<void> rsvpToOccurrence(String occurrenceId, String userId, String status, {int reminderMinutesBefore = 60}) async {
    await _c.from('event_occurrence_rsvps').upsert({
      'occurrence_id': occurrenceId,
      'user_id': userId,
      'status': status,
      'reminder_minutes_before': reminderMinutesBefore,
      'reminder_sent_at': null,
    }, onConflict: 'occurrence_id,user_id');
  }

  Future<Map<String, dynamic>?> myOccurrenceRsvp(String occurrenceId, String userId) async => await _c
      .from('event_occurrence_rsvps')
      .select()
      .eq('occurrence_id', occurrenceId)
      .eq('user_id', userId)
      .maybeSingle();

  Future<List<Map<String, dynamic>>> listOccurrenceRsvps(String occurrenceId, {String? status}) async {
    var req = _c.from('event_occurrence_rsvps').select('*, users(id, username, display_name, profile_photo_url)').eq('occurrence_id', occurrenceId);
    if (status != null) req = req.eq('status', status);
    final rows = await req.order('created_at');
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<int> occurrenceGoingCount(String occurrenceId) async {
    final rows = await _c.from('event_occurrence_rsvps').select('id').eq('occurrence_id', occurrenceId).eq('status', 'going');
    return (rows as List).length;
  }

  // -- Analytics (Step 13, migrations 064/065) ---------------------------
  // All gated server-side by the view_analytics permission (or global
  // admin/mod) — callers without it get a PostgrestException, which the
  // screen surfaces as an access-denied state rather than empty data.

  Future<List<Map<String, dynamic>>> communityMemberGrowth(String communityId, {int daysBack = 30}) async {
    final rows = await _c.rpc('community_member_growth', params: {'p_community_id': communityId, 'days_back': daysBack});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> communityDailyActiveMembers(String communityId, {int daysBack = 30}) async {
    final rows = await _c.rpc('community_daily_active_members', params: {'p_community_id': communityId, 'days_back': daysBack});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> communityRetention(String communityId) async {
    final rows = await _c.rpc('community_retention', params: {'p_community_id': communityId});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> communityPopularPosts(String communityId, {int daysBack = 30, int limit = 10}) async {
    final rows = await _c.rpc('community_popular_posts', params: {'p_community_id': communityId, 'days_back': daysBack, 'result_limit': limit});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> communityModeratorActivity(String communityId, {int daysBack = 30}) async {
    final rows = await _c.rpc('community_moderator_activity', params: {'p_community_id': communityId, 'days_back': daysBack});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<Map<String, dynamic>> communityHealthScore(String communityId) async {
    final rows = await _c.rpc('community_health_score', params: {'p_community_id': communityId});
    return ((rows as List).first) as Map<String, dynamic>;
  }
}

/// Page Analytics (Step 11): daily summary, audience growth, and top posts,
/// backed by migration 084_pages_analytics_step11.sql. Mirrors
/// [CommunityRepository]'s analytics methods above. All RPCs are gated
/// server-side by the `view_analytics` page permission (or owner role) —
/// a caller without it gets an empty/denied result, not raw data.
class PageAnalyticsRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  Future<List<Map<String, dynamic>>> summary(String pageId, {int daysBack = 30}) async {
    final rows = await _c.rpc('page_analytics_summary', params: {'p_page_id': pageId, 'days_back': daysBack});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> audienceGrowth(String pageId, {int daysBack = 30}) async {
    final rows = await _c.rpc('page_audience_growth', params: {'p_page_id': pageId, 'days_back': daysBack});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> topPosts(String pageId, {int daysBack = 30, int limit = 10}) async {
    final rows = await _c.rpc('page_top_posts', params: {'p_page_id': pageId, 'days_back': daysBack, 'result_limit': limit});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Fire-and-forget: called once per post render in the feed/detail view.
  /// Never throws into the caller — analytics recording must not break the
  /// content it's measuring.
  Future<void> recordImpression(String postId) async {
    try {
      await _c.rpc('record_page_impression', params: {'p_post_id': postId});
    } catch (_) {
      // Silently ignore — impressions are best-effort telemetry.
    }
  }

  /// Called when a post is opened/scrolled into sustained view. Deduped
  /// server-side to once per viewer per 12h.
  Future<void> recordView(String postId) async {
    try {
      await _c.rpc('record_page_post_view', params: {'p_post_id': postId});
    } catch (_) {
      // Silently ignore — view tracking is best-effort telemetry.
    }
  }
}

/// Backs the Professional Page System (migrations 072-074). This is a thin,
/// un-privileged client — every permission check (owner/manage_content/
/// manage_settings/...) is enforced server-side via RLS and the
/// current_user_page_role / current_user_has_page_permission functions, so
/// this repository can't be used to bypass anything the database wouldn't
/// already allow. Only Step 3 (Page Creation) methods live here for now;
/// later steps (roles, followers, posts, reviews, analytics, messaging,
/// reports) extend this same class.
class PageRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  Future<List<Map<String, dynamic>>> listCategories() async {
    final rows = await _c.from('page_categories').select().order('name');
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Debounced-callsite friendly: checks reserved words, collision with an
  /// existing personal profile handle, and collision with another page's
  /// username, all in one round trip (see is_page_username_available,
  /// migration 072).
  Future<bool> isUsernameAvailable(String username) async {
    final result = await _c.rpc('is_page_username_available', params: {'p_username': username});
    return result as bool? ?? false;
  }

  /// Creates the page. owner_id/created_by must be the current user (enforced
  /// by RLS's `pages_insert` policy regardless of what's sent here).
  Future<Map<String, dynamic>> createPage(Map<String, dynamic> payload) async =>
      await _c.from('pages').insert(payload).select().single();

  Future<Map<String, dynamic>?> getPage(String pageId) async =>
      await _c.from('pages').select().eq('id', pageId).maybeSingle();

  Future<Map<String, dynamic>?> getPageByUsername(String username) async =>
      await _c.from('pages').select().eq('username', username).maybeSingle();

  Future<void> updatePage(String pageId, Map<String, dynamic> patch) async {
    await _c.from('pages').update(patch).eq('id', pageId);
  }

  /// Pages owned or staffed by the current user, most recent first — powers
  /// a "Your Pages" list on the create/manage entry point. Mirrors
  /// CommunityRepository.listMyCommunities's proven pattern.
  Future<List<Map<String, dynamic>>> listMyPages(String userId) async {
    final ownedRows = await _c
        .from('pages')
        .select()
        .eq('owner_id', userId)
        .isFilter('deleted_at', null)
        .order('created_at', ascending: false);
    final staffRows = await _c
        .from('page_roles')
        .select('created_at, pages(*)')
        .eq('user_id', userId)
        .order('created_at', ascending: false);

    final owned = (ownedRows as List).cast<Map<String, dynamic>>();
    final staffed = (staffRows as List)
        .map((e) => e['pages'] as Map<String, dynamic>?)
        .whereType<Map<String, dynamic>>()
        .where((p) => p['deleted_at'] == null)
        .toList();

    final seen = <String>{};
    final all = <Map<String, dynamic>>[];
    for (final p in [...owned, ...staffed]) {
      if (seen.add(p['id'] as String)) {
        all.add(p);
      }
    }
    all.sort((a, b) => (b['created_at'] as String).compareTo(a['created_at'] as String));
    return all;
  }

  Future<String> uploadLogo(String pageId, XFile image) async =>
      MediaUploadService().uploadPageImage(pageId: pageId, image: image, kind: PageImageKind.logo);

  Future<String> uploadCover(String pageId, XFile image) async =>
      MediaUploadService().uploadPageImage(pageId: pageId, image: image, kind: PageImageKind.cover);

  Future<String?> currentUserPageRole(String pageId) async {
    final result = await _c.rpc('current_user_page_role', params: {'p_page_id': pageId});
    return result as String?;
  }

  Future<bool> hasPagePermission(String pageId, String permissionKey) async {
    final result = await _c.rpc('current_user_has_page_permission', params: {'p_page_id': pageId, 'p_permission_key': permissionKey});
    return result as bool? ?? false;
  }

  // -- Team management (Step 5, migration 075) -----------------------------

  /// Full permission catalog, for explaining what each role can do.
  Future<List<Map<String, dynamic>>> listPagePermissions() async {
    final rows = await _c.from('page_permissions').select().order('key');
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// role -> allowed permission keys, for rendering a capability matrix.
  Future<Map<String, Set<String>>> listRolePermissionMatrix() async {
    final rows = await _c.from('page_role_permissions').select('role, permission_key').eq('allowed', true);
    final matrix = <String, Set<String>>{};
    for (final row in (rows as List).cast<Map<String, dynamic>>()) {
      matrix.putIfAbsent(row['role'] as String, () => {}).add(row['permission_key'] as String);
    }
    return matrix;
  }

  /// Team roster (excludes the owner, who lives on `pages.owner_id`, not
  /// `page_roles` — see migration 072's `current_user_page_role`). RLS's
  /// `page_roles_select` policy lets any team member view the full roster
  /// once they're on it themselves.
  Future<List<Map<String, dynamic>>> listTeamMembers(String pageId) async {
    final rows = await _c
        .from('page_roles')
        .select('user_id, role, created_at, granted_by, users!page_roles_user_id_fkey(username, display_name, profile_photo_url)')
        .eq('page_id', pageId)
        .order('created_at');
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Adds a team member by username. No accept/decline step — unlike
  /// community invites, `page_roles` has no pending state, so this takes
  /// effect immediately for whoever has `manage_roles` (or is the owner).
  Future<void> addTeamMember(String pageId, String username, String role) async {
    await _c.rpc('add_page_team_member', params: {'p_page_id': pageId, 'p_username': username, 'p_role': role});
  }

  Future<void> updateTeamMemberRole(String pageId, String userId, String role) async {
    await _c.rpc('update_page_team_member_role', params: {'p_page_id': pageId, 'p_user_id': userId, 'p_role': role});
  }

  Future<void> removeTeamMember(String pageId, String userId) async {
    await _c.rpc('remove_page_team_member', params: {'p_page_id': pageId, 'p_user_id': userId});
  }

  // -- Followers (Step 6 CTA / basic Step 8 primitive, migration 072) ------
  // `follower_count` on `pages` is denormalized by trg_page_follower_count,
  // so callers should re-fetch the page (or optimistically +-1 locally)
  // after these rather than trusting a stale cached count.

  Future<void> followPage(String pageId) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) return;
    await _c.from('page_followers').upsert({'page_id': pageId, 'user_id': uid});
  }

  Future<void> unfollowPage(String pageId) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) return;
    await _c.from('page_followers').delete().eq('page_id', pageId).eq('user_id', uid);
  }

  Future<bool> isFollowingPage(String pageId) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) return false;
    final row = await _c.from('page_followers').select('page_id').eq('page_id', pageId).eq('user_id', uid).maybeSingle();
    return row != null;
  }

  /// Follow row for the current user on this page (following/favorite/notify
  /// in one round trip), or null if not following. Used by the profile
  /// screen instead of separate `isFollowingPage` + favorite/notify fetches.
  Future<Map<String, dynamic>?> getFollowState(String pageId) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) return null;
    return await _c.from('page_followers').select('favorite, notify').eq('page_id', pageId).eq('user_id', uid).maybeSingle();
  }

  // -- Followers (Step 8, migration 077/078) --------------------------------

  /// Star/unstar a page the current user already follows, for quick access
  /// from `listFollowedPages`. No-ops silently if not currently following
  /// (there's no row to flip) — callers should only surface this once
  /// `isFollowingPage`/`listFollowedPages` confirms the follow exists.
  Future<void> setPageFavorite(String pageId, bool favorite) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) return;
    await _c.from('page_followers').update({'favorite': favorite}).eq('page_id', pageId).eq('user_id', uid);
  }

  /// Per-page notification preference for an existing follow (whether new
  /// posts from this page should notify the current user).
  Future<void> setPageFollowNotify(String pageId, bool notify) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) return;
    await _c.from('page_followers').update({'notify': notify}).eq('page_id', pageId).eq('user_id', uid);
  }

  /// Pages the current user follows, favorites first then most recently
  /// followed — powers a "Followed Pages" list.
  Future<List<Map<String, dynamic>>> listFollowedPages() async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) return const [];
    final rows = await _c
        .from('page_followers')
        .select('favorite, notify, created_at, pages(*)')
        .eq('user_id', uid)
        .order('favorite', ascending: false)
        .order('created_at', ascending: false);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Team-only: invites users (by @username) to follow the page. Already-
  /// following users, unknown usernames, and duplicate invites are skipped
  /// server-side; returns how many new invites were actually created.
  /// Requires `manage_content` (enforced by the RPC, not just the client).
  Future<int> inviteUsersToFollowPage(String pageId, List<String> usernames) async {
    final result = await _c.rpc('invite_users_to_follow_page', params: {'p_page_id': pageId, 'p_usernames': usernames});
    return (result as int?) ?? 0;
  }

  /// Team-only (`view_analytics`): total followers plus 7/30-day growth.
  Future<Map<String, dynamic>> getPageFollowerStats(String pageId) async {
    final rows = await _c.rpc('get_page_follower_stats', params: {'p_page_id': pageId});
    final list = rows as List;
    return list.isEmpty ? const {'total_followers': 0, 'new_last_7d': 0, 'new_last_30d': 0} : (list.first as Map<String, dynamic>);
  }

  /// Team-only (`view_analytics`): paginated follower roster.
  Future<List<Map<String, dynamic>>> listPageFollowers(String pageId, {int limit = 50, int offset = 0}) async {
    final rows = await _c.rpc('list_page_followers', params: {'p_page_id': pageId, 'p_limit': limit, 'p_offset': offset});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  // -- Messaging (Step 9, migration 080) ------------------------------------
  // page_messages itself dates to migration 074 (Step 2); this block is the
  // client-side surface for the automation/inbox layer added in 080.

  /// Messages for a single thread: the current user's own conversation with
  /// the page (customer mode) when [otherUserId] is null, or a specific
  /// customer's thread (team mode, requires manage_messages/owner — RLS
  /// enforces this regardless) when it's provided. Oldest first.
  Future<List<Map<String, dynamic>>> listPageMessages(String pageId, {String? otherUserId}) async {
    final uid = otherUserId ?? SupabaseConfig.currentUserId;
    if (uid == null) return const [];
    final rows = await _c.from('page_messages').select().eq('page_id', pageId).eq('user_id', uid).order('created_at');
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Sends a message in a thread. Customer mode ([otherUserId] null): sent
  /// as the current user. Team mode: sent as the page, on behalf of
  /// [otherUserId]'s thread, with `sent_by` recording which team member
  /// actually sent it (shown in the inbox, distinct from automated replies
  /// which leave `sent_by` null).
  Future<void> sendPageMessage(String pageId, {String? otherUserId, String? content}) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) return;
    if (otherUserId == null) {
      await _c.from('page_messages').insert({'page_id': pageId, 'user_id': uid, 'sender_type': 'user', 'content': content});
    } else {
      await _c.from('page_messages').insert({'page_id': pageId, 'user_id': otherUserId, 'sender_type': 'page', 'sent_by': uid, 'content': content});
    }
  }

  /// Team-only (`manage_messages`/owner): one row per customer thread, most
  /// recently active first, with an unread count for the inbox badge.
  Future<List<Map<String, dynamic>>> listPageMessageThreads(String pageId) async {
    final rows = await _c.rpc('list_page_message_threads', params: {'p_page_id': pageId});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<void> markPageThreadRead(String pageId, String otherUserId) async {
    await _c.rpc('mark_page_thread_read', params: {'p_page_id': pageId, 'p_user_id': otherUserId});
  }

  Future<List<Map<String, dynamic>>> listQuickReplies(String pageId) async {
    final rows = await _c.from('page_quick_replies').select().eq('page_id', pageId).order('sort_order').order('created_at');
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<void> addQuickReply(String pageId, String title, String content) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) return;
    await _c.from('page_quick_replies').insert({'page_id': pageId, 'title': title, 'content': content, 'created_by': uid});
  }

  Future<void> deleteQuickReply(String id) async {
    await _c.from('page_quick_replies').delete().eq('id', id);
  }

  /// Auto-reply / away-message / business-hours-schedule settings, read
  /// straight off the `pages` row (see migration 080) rather than a
  /// dedicated RPC — same fields `getPage` already returns.
  Future<void> updateMessagingSettings(
    String pageId, {
    bool? autoReplyEnabled,
    String? autoReplyMessage,
    bool? awayMessageEnabled,
    String? awayMessage,
    Map<String, dynamic>? businessHoursSchedule,
  }) async {
    final patch = <String, dynamic>{
      if (autoReplyEnabled != null) 'auto_reply_enabled': autoReplyEnabled,
      if (autoReplyMessage != null) 'auto_reply_message': autoReplyMessage,
      if (awayMessageEnabled != null) 'away_message_enabled': awayMessageEnabled,
      if (awayMessage != null) 'away_message': awayMessage,
      if (businessHoursSchedule != null) 'business_hours_schedule': businessHoursSchedule,
    };
    if (patch.isEmpty) return;
    await _c.from('pages').update(patch).eq('id', pageId);
  }

  // -- Page content: posts (Step 7, migration 073) -------------------------
  // post_type in ('post','photo','video','poll','offer','job','article');
  // status in ('draft','scheduled','published','archived'). Drafts/
  // scheduled/archived are only visible to team (page_posts_select RLS),
  // so listPagePosts naturally returns only what the caller is allowed to
  // see without any extra client-side filtering.

  Future<List<Map<String, dynamic>>> listPagePosts(String pageId, {String? status}) async {
    var q = _c.from('page_posts').select().eq('page_id', pageId).isFilter('deleted_at', null);
    final data = await (status == null ? q : q.eq('status', status)).order('pinned', ascending: false).order('created_at', ascending: false);
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<Map<String, dynamic>?> getPagePost(String postId) async =>
      await _c.from('page_posts').select().eq('id', postId).maybeSingle();

  Future<Map<String, dynamic>> createPagePost(Map<String, dynamic> payload) async =>
      await _c.from('page_posts').insert(payload).select().single();

  Future<void> updatePagePost(String postId, Map<String, dynamic> patch) async {
    await _c.from('page_posts').update(patch).eq('id', postId);
  }

  /// Soft delete, matching every other content table in this codebase
  /// (posts, communities, ...) — keeps the row for audit/moderation
  /// history instead of a hard delete.
  Future<void> deletePagePost(String postId) async {
    await _c.from('page_posts').update({'deleted_at': DateTime.now().toIso8601String()}).eq('id', postId);
  }

  /// A page shows at most one pinned post at a time — enforced here (not
  /// in the DB, which allows it per-row) by unpinning any existing pin
  /// before setting a new one.
  Future<void> setPagePostPinned(String pageId, String postId, bool pinned) async {
    if (pinned) {
      await _c.from('page_posts').update({'pinned': false}).eq('page_id', pageId).eq('pinned', true);
    }
    await _c.from('page_posts').update({'pinned': pinned}).eq('id', postId);
  }

  Future<UploadedPostImage> uploadPagePostImage(String pageId, String postId, XFile image) async =>
      MediaUploadService().uploadPagePostImage(pageId: pageId, postId: postId, image: image);

  // -- Page content: events (Step 7, migration 073) -------------------------

  Future<List<Map<String, dynamic>>> listPageEvents(String pageId) async {
    final rows = await _c.from('page_events').select().eq('page_id', pageId).isFilter('deleted_at', null).order('start_time');
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<Map<String, dynamic>> createPageEvent(Map<String, dynamic> payload) async =>
      await _c.from('page_events').insert(payload).select().single();

  Future<void> updatePageEvent(String eventId, Map<String, dynamic> patch) async {
    await _c.from('page_events').update(patch).eq('id', eventId);
  }

  Future<void> deletePageEvent(String eventId) async {
    await _c.from('page_events').update({'deleted_at': DateTime.now().toIso8601String()}).eq('id', eventId);
  }

  Future<String> uploadPageEventCover(String pageId, String eventId, XFile image) async =>
      MediaUploadService().uploadPageEventCover(pageId: pageId, eventId: eventId, image: image);

  // -- Page content: reviews (Step 10, migration 082) ------------------------

  /// Paginated reviews via `get_page_reviews`, includes each row's
  /// `voted_helpful` flag for the current caller so the UI doesn't need a
  /// second round-trip to know whether to show a filled or outline thumb.
  Future<List<Map<String, dynamic>>> listPageReviews(
    String pageId, {
    int limit = 20,
    int offset = 0,
    String sort = 'recent', // 'recent' | 'helpful' | 'highest' | 'lowest'
  }) async {
    final rows = await _c.rpc('get_page_reviews', params: {
      'p_page_id': pageId,
      'p_limit': limit,
      'p_offset': offset,
      'p_sort': sort,
    });
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Star-count histogram (5..1) for the rating summary bar.
  Future<Map<int, int>> pageRatingBreakdown(String pageId) async {
    final rows = await _c.rpc('get_page_rating_breakdown', params: {'p_page_id': pageId});
    return {for (final r in (rows as List).cast<Map<String, dynamic>>()) (r['rating'] as num).toInt(): (r['count'] as num).toInt()};
  }

  /// The caller's own review for this page, if any — used to switch the
  /// "Write a review" CTA into "Edit your review".
  Future<Map<String, dynamic>?> myPageReview(String pageId) async {
    final uid = _c.auth.currentUser?.id;
    if (uid == null) return null;
    final rows = await _c.from('page_reviews').select().eq('page_id', pageId).eq('user_id', uid).limit(1);
    final list = (rows as List).cast<Map<String, dynamic>>();
    return list.isEmpty ? null : list.first;
  }

  /// Creates or updates the caller's review for this page (unique on
  /// page_id + user_id, so an upsert is the natural "write or edit" verb).
  Future<void> upsertPageReview(String pageId, {required int rating, String? title, required String body}) async {
    final uid = _c.auth.currentUser?.id;
    if (uid == null) throw StateError('Must be signed in to review.');
    await _c.from('page_reviews').upsert({
      'page_id': pageId,
      'user_id': uid,
      'rating': rating,
      'title': title,
      'body': body,
    }, onConflict: 'page_id,user_id');
  }

  Future<void> deletePageReview(String reviewId) async {
    await _c.from('page_reviews').delete().eq('id', reviewId);
  }

  Future<void> toggleReviewHelpful(String reviewId, bool helpful) async {
    final uid = _c.auth.currentUser?.id;
    if (uid == null) throw StateError('Must be signed in.');
    if (helpful) {
      await _c.from('page_review_helpful_votes').upsert({'review_id': reviewId, 'user_id': uid});
    } else {
      await _c.from('page_review_helpful_votes').delete().eq('review_id', reviewId).eq('user_id', uid);
    }
  }

  /// Owner/`manage_reviews` team member replies to a review.
  Future<void> respondToPageReview(String reviewId, String response) async {
    await _c.from('page_reviews').update({'owner_response': response}).eq('id', reviewId);
  }

  /// Owner/`manage_reviews` team member hides a review directly (spam,
  /// off-topic) without going through the formal site-moderator report
  /// flow. `restore` sets it back to published.
  Future<void> setPageReviewVisibility(String reviewId, {required bool hidden}) async {
    await _c.from('page_reviews').update({'status': hidden ? 'hidden' : 'published'}).eq('id', reviewId);
  }

  /// Formal abuse report on a review — goes to site-level moderators only,
  /// never to the page's own team (same reasoning as `page_reports`, 074).
  Future<void> reportPageReview(String reviewId, String pageId, String reason, {String? details}) async {
    final uid = _c.auth.currentUser?.id;
    if (uid == null) throw StateError('Must be signed in to report.');
    await _c.from('page_review_reports').insert({
      'review_id': reviewId,
      'page_id': pageId,
      'reporter_id': uid,
      'reason': reason,
      'details': details,
    });
  }

  // ---------------------------------------------------------------------
  // Discovery (Step 12) — backed by 085_pages_discovery_step12.sql.
  // Every RPC below re-checks pages.status = 'published' server-side, so
  // results never leak drafts/suspended pages regardless of caller role.
  // ---------------------------------------------------------------------

  Future<List<Map<String, dynamic>>> searchPages({
    String? query,
    String? categoryId,
    String? pageType,
    bool verifiedOnly = false,
    int limit = 20,
    int offset = 0,
  }) async {
    final rows = await _c.rpc('page_search', params: {
      'p_query': query,
      'p_category_id': categoryId,
      'p_page_type': pageType,
      'p_verified_only': verifiedOnly,
      'result_limit': limit,
      'result_offset': offset,
    });
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Categories with live page counts, for the Discovery browse grid.
  /// Distinct from [listCategories] above (which is the plain lookup used
  /// by the Create/Edit Page form's category picker).
  Future<List<Map<String, dynamic>>> discoverCategories() async {
    final rows = await _c.rpc('page_categories_list');
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> nearbyPagesByText({String? country, String? location, int limit = 20}) async {
    final rows = await _c.rpc('page_nearby', params: {'p_country': country, 'p_location': location, 'result_limit': limit});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// True geo nearby, once a page has latitude/longitude set (no UI
  /// captures these yet — see migration 085's note on `page_nearby_geo`).
  Future<List<Map<String, dynamic>>> nearbyPagesByGeo(double lat, double lng, {double radiusKm = 50, int limit = 20}) async {
    final rows = await _c.rpc('page_nearby_geo', params: {'p_lat': lat, 'p_lng': lng, 'p_radius_km': radiusKm, 'result_limit': limit});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> suggestedPages({int limit = 10}) async {
    final rows = await _c.rpc('page_suggested', params: {'result_limit': limit});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> trendingPages({int daysBack = 7, int limit = 10}) async {
    final rows = await _c.rpc('page_trending', params: {'days_back': daysBack, 'result_limit': limit});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> verifiedPages({int limit = 20, int offset = 0}) async {
    final rows = await _c.rpc('page_verified_list', params: {'result_limit': limit, 'result_offset': offset});
    return (rows as List).cast<Map<String, dynamic>>();
  }

  // ---------------------------------------------------------------------
  // Real-money payments via eSewa (Step 15b) — backed by
  // 090_pages_payments_esewa.sql + the esewa-payment edge function.
  // initiate_page_payment() is the only DB entry point (SECURITY DEFINER,
  // no secrets); the actual eSewa handoff needs a signed POST form the
  // client can't safely build itself (the secret key must stay
  // server-side), so the edge function's /init/<id> endpoint returns the
  // signed fields as JSON (see esewa_launcher.dart for why: Supabase Edge
  // Functions rewrite any HTML response on GET to text/plain, so the
  // function can never serve a renderable page directly — the app builds
  // the tiny auto-submit form itself from these fields).
  // ---------------------------------------------------------------------

  /// Creates a pending payment + its purpose-specific row (donation/
  /// subscriber/order) and returns the transaction id used to build the
  /// eSewa redirect URL.
  Future<String> initiatePagePayment({
    required String pageId,
    required String purpose, // 'donation' | 'subscription' | 'marketplace_order'
    required int amountCents,
    String? message,
    String? tierId,
    String? itemId,
    int quantity = 1,
  }) async {
    final txnId = await _c.rpc('initiate_page_payment', params: {
      'p_page_id': pageId,
      'p_purpose': purpose,
      'p_amount_cents': amountCents,
      'p_message': message,
      'p_tier_id': tierId,
      'p_item_id': itemId,
      'p_quantity': quantity,
    });
    return txnId as String;
  }

  /// JSON endpoint returning the signed eSewa form fields for
  /// [transactionId] — fetch this, then hand the result to
  /// `openEsewaPayment()` in esewa_launcher.dart. Do NOT open this URL
  /// directly in a browser; see the class-doc note above.
  String esewaInitUrl(String transactionId) => '${AppEnv.supabaseUrl}/functions/v1/esewa-payment/init/$transactionId';

  Future<Map<String, dynamic>> checkPageMonetizationEligibility(String pageId) async {
    final result = await _c.rpc('check_page_monetization_eligibility', params: {'p_page_id': pageId});
    return result as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>?> getPaymentTransaction(String transactionId) async =>
      await _c.from('page_payment_transactions').select().eq('id', transactionId).maybeSingle();

  /// Live status updates for [transactionId] while the person is off in
  /// the eSewa browser flow — resolves once the edge function's callback
  /// has flipped the row to 'completed'/'failed'. Mirrors the channel-
  /// based postgres_changes pattern already used for page_messages,
  /// rather than the higher-level .stream() builder.
  RealtimeChannel watchPaymentTransaction(String transactionId, void Function(Map<String, dynamic> row) onChange) {
    return _c
        .channel('public:page_payment_transactions-$transactionId')
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'page_payment_transactions',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'id', value: transactionId),
          callback: (payload) => onChange(payload.newRecord),
        )
        .subscribe();
  }

  // ---------------------------------------------------------------------
  // Subscription tiers (Step 15/15b) — RLS: active tiers on a published
  // page are public; full list + write access needs manage_monetization.
  // ---------------------------------------------------------------------

  Future<List<Map<String, dynamic>>> listSubscriptionTiers(String pageId) async {
    final rows = await _c.from('page_subscription_tiers').select().eq('page_id', pageId).order('sort_order');
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// Lightweight existence check for the public Page Profile: does this
  /// page have anything a visitor could actually subscribe to right now?
  /// Deliberately filters to `active = true` even though the caller might
  /// be a manager who can also see inactive drafts via RLS — a manager
  /// with only unpublished drafts should see the same "nothing to show
  /// yet" state a visitor would, not a false positive from their own
  /// draft.
  Future<bool> hasVisibleSubscriptionTiers(String pageId) async {
    final rows = await _c.from('page_subscription_tiers').select('id').eq('page_id', pageId).eq('active', true).limit(1);
    return (rows as List).isNotEmpty;
  }

  Future<void> upsertSubscriptionTier(String pageId, Map<String, dynamic> tier) async {
    final payload = {...tier, 'page_id': pageId};
    if (tier['id'] != null) {
      final id = payload.remove('id');
      await _c.from('page_subscription_tiers').update(payload).eq('id', id as String);
    } else {
      await _c.from('page_subscription_tiers').insert(payload);
    }
  }

  Future<void> deleteSubscriptionTier(String tierId) async {
    await _c.from('page_subscription_tiers').delete().eq('id', tierId);
  }

  /// The caller's own subscription row for this page, if any — null means
  /// never subscribed; status may be 'inactive' (payment never completed)
  /// or 'cancelled'/'past_due' from an earlier lapsed subscription.
  Future<Map<String, dynamic>?> mySubscription(String pageId) async {
    final uid = _c.auth.currentUser?.id;
    if (uid == null) return null;
    return await _c.from('page_subscribers').select().eq('page_id', pageId).eq('user_id', uid).maybeSingle();
  }

  // ---------------------------------------------------------------------
  // Marketplace items + orders (Step 15/15b)
  // ---------------------------------------------------------------------

  Future<List<Map<String, dynamic>>> listMarketplaceItems(String pageId) async {
    final rows = await _c.from('page_marketplace_items').select().eq('page_id', pageId).order('created_at', ascending: false);
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// Lightweight existence check for the public Page Profile — same
  /// reasoning as [hasVisibleSubscriptionTiers]: only counts listings a
  /// visitor could actually see and buy ('active' or 'sold_out'), so a
  /// manager with only draft listings gets the same empty state a visitor
  /// would.
  Future<bool> hasVisibleMarketplaceItems(String pageId) async {
    final rows = await _c.from('page_marketplace_items').select('id').eq('page_id', pageId).inFilter('status', ['active', 'sold_out']).limit(1);
    return (rows as List).isNotEmpty;
  }

  Future<void> upsertMarketplaceItem(String pageId, Map<String, dynamic> item) async {
    final payload = {...item, 'page_id': pageId};
    if (item['id'] != null) {
      final id = payload.remove('id');
      await _c.from('page_marketplace_items').update(payload).eq('id', id as String);
    } else {
      await _c.from('page_marketplace_items').insert(payload);
    }
  }

  Future<void> deleteMarketplaceItem(String itemId) async {
    await _c.from('page_marketplace_items').delete().eq('id', itemId);
  }

  Future<List<Map<String, dynamic>>> myMarketplaceOrders(String pageId) async {
    final uid = _c.auth.currentUser?.id;
    if (uid == null) return const [];
    final rows = await _c.from('page_marketplace_orders').select().eq('page_id', pageId).eq('buyer_id', uid).order('created_at', ascending: false);
    return List<Map<String, dynamic>>.from(rows as List);
  }
}

/// Backs Step 17 (Search Integration) via the search_posts RPC (migration
/// 037) — text/hashtag/mention/author/community/media-type/date filters
/// plus sort, all enforced through normal RLS (the RPC is SECURITY
/// INVOKER, not DEFINER, so it can never surface a post the caller
/// couldn't otherwise see).
class SearchRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  Future<List<PostModel>> searchPosts({
    String? query,
    String? tag,
    String? mentionedUsername,
    String? authorUsername,
    String? communityId,
    String? mediaType,
    DateTime? dateFrom,
    DateTime? dateTo,
    String sort = 'recent',
    int pageSize = 20,
    int pageOffset = 0,
  }) async {
    final data = await _c.rpc('search_posts', params: {
      'viewer_id': _c.auth.currentUser?.id,
      'q': query,
      'p_tag': tag,
      'p_mentioned_username': mentionedUsername,
      'p_author_username': authorUsername,
      'p_community_id': communityId,
      'p_media_type': mediaType,
      'p_date_from': dateFrom?.toUtc().toIso8601String(),
      'p_date_to': dateTo?.toUtc().toIso8601String(),
      'p_sort': sort,
      'page_size': pageSize,
      'page_offset': pageOffset,
    });
    return (data as List).map((e) => PostModel.fromMap(e as Map<String, dynamic>)).toList();
  }
}

class ProfileRepository {
  SupabaseClient get _c => SupabaseConfig.client;
  Future<Map<String, dynamic>?> loadProfile(String userId) async => await _c.from('users').select().eq('id', userId).maybeSingle();
  Future<int> followers(String userId) async => await _c.from('user_follows').count(CountOption.exact).eq('following_id', userId);
  Future<int> following(String userId) async => await _c.from('user_follows').count(CountOption.exact).eq('follower_id', userId);
  Future<void> updateProfile(String userId, Map<String, dynamic> payload) => _c.from('users').update(payload).eq('id', userId);
  Future<void> follow(String targetId, String userId) => _c.from('user_follows').upsert({'following_id': targetId, 'follower_id': userId});
  Future<void> unfollow(String targetId, String userId) => _c.from('user_follows').delete().match({'following_id': targetId, 'follower_id': userId});
  Future<void> block(String targetId, String userId) => _c.from('user_blocks').upsert({'blocked_id': targetId, 'blocker_id': userId});
  Future<void> unblock(String targetId, String userId) => _c.from('user_blocks').delete().match({'blocked_id': targetId, 'blocker_id': userId});

  Future<bool> isFollowing(String targetId, String userId) async {
    final row = await _c.from('user_follows').select('follower_id').match({'following_id': targetId, 'follower_id': userId}).maybeSingle();
    return row != null;
  }

  Future<bool> isBlocked(String targetId, String userId) async {
    final row = await _c.from('user_blocks').select('blocker_id').match({'blocked_id': targetId, 'blocker_id': userId}).maybeSingle();
    return row != null;
  }

  /// People the user follows, for the "tag friends" picker default list.
  Future<List<Map<String, dynamic>>> followingUsers(String userId, {int limit = 30}) async {
    final rows = await _c
        .from('user_follows')
        .select('users!user_follows_following_id_fkey(id, username, profile_photo_url)')
        .eq('follower_id', userId)
        .limit(limit);
    return (rows as List).map((r) => Map<String, dynamic>.from(r['users'] as Map)).toList();
  }

  /// Username search for the "tag friends" picker, once the person types.
  Future<List<Map<String, dynamic>>> searchUsersByUsername(String query, {int limit = 20}) async {
    if (query.trim().isEmpty) return const [];
    final rows = await _c.from('users').select('id, username, profile_photo_url').ilike('username', '%${query.trim()}%').limit(limit);
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// Batch profile lookup by id — used to resolve a stored id list (e.g.
  /// page_posts.mention_ids) back into displayable username/avatar chips
  /// when re-opening something for editing.
  Future<List<Map<String, dynamic>>> usersByIds(List<String> ids) async {
    if (ids.isEmpty) return const [];
    final rows = await _c.from('users').select('id, username, profile_photo_url').inFilter('id', ids);
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// Published (non-removed) post count — the "Posts" stat on a profile.
  Future<int> postCount(String userId) async =>
      await _c.from('posts').count(CountOption.exact).eq('author_id', userId).eq('is_removed', false);

  /// Pin/unpin a post to the top of your own profile grid. Pass null to
  /// unpin. Server-side, a post can only be pinned by its own author (see
  /// guard_user_update trigger).
  Future<void> setPinnedPost(String userId, String? postId) =>
      _c.from('users').update({'pinned_post_id': postId}).eq('id', userId);

  /// Close friends: a private list only the owner can see (not visible to
  /// the friend being added), same as Instagram's close friends list.
  Future<List<String>> closeFriendIds(String userId) async {
    final rows = await _c.from('close_friends').select('friend_id').eq('user_id', userId);
    return (rows as List).map((r) => r['friend_id'] as String).toList();
  }

  Future<void> addCloseFriend(String userId, String friendId) =>
      _c.from('close_friends').upsert({'user_id': userId, 'friend_id': friendId});

  Future<void> removeCloseFriend(String userId, String friendId) =>
      _c.from('close_friends').delete().match({'user_id': userId, 'friend_id': friendId});

  Future<List<RecommendedUser>> followersList(String userId, {int limit = 100}) async {
    final data = await _c
        .from('user_follows')
        .select('users!user_follows_follower_id_fkey(id, username, profile_photo_url)')
        .eq('following_id', userId)
        .order('created_at', ascending: false)
        .limit(limit);
    return (data as List).map((row) => row['users']).whereType<Map<String, dynamic>>().map(RecommendedUser.fromMap).toList();
  }

  Future<List<RecommendedUser>> followingList(String userId, {int limit = 100}) async {
    final data = await _c
        .from('user_follows')
        .select('users!user_follows_following_id_fkey(id, username, profile_photo_url)')
        .eq('follower_id', userId)
        .order('created_at', ascending: false)
        .limit(limit);
    return (data as List).map((row) => row['users']).whereType<Map<String, dynamic>>().map(RecommendedUser.fromMap).toList();
  }

  Future<String> uploadProfileImage(String userId, XFile file, ProfileImageKind kind) =>
      MediaUploadService().uploadProfileImage(userId: userId, image: file, kind: kind);

  /// People [userId] has blocked — backs the "Blocked accounts" list in
  /// Settings, where they can be unblocked one at a time.
  Future<List<RecommendedUser>> blockedUsersList(String userId, {int limit = 200}) async {
    final data = await _c
        .from('user_blocks')
        .select('users!user_blocks_blocked_id_fkey(id, username, profile_photo_url)')
        .eq('blocker_id', userId)
        .order('created_at', ascending: false)
        .limit(limit);
    return (data as List).map((row) => row['users']).whereType<Map<String, dynamic>>().map(RecommendedUser.fromMap).toList();
  }

  /// A small, shuffled batch of people [userId] doesn't already follow (and
  /// isn't blocked by/hasn't blocked) — backs the "You may know these
  /// people" row on the home feed.
  Future<List<RecommendedUser>> recommendedUsers(String userId, {int limit = 10}) async {
    final followingRows = await _c.from('user_follows').select('following_id').eq('follower_id', userId);
    final blockedRows = await _c.from('user_blocks').select('blocker_id, blocked_id').or('blocker_id.eq.$userId,blocked_id.eq.$userId');

    final excludeIds = <String>{userId};
    for (final row in (followingRows as List)) {
      excludeIds.add(row['following_id'].toString());
    }
    for (final row in (blockedRows as List)) {
      excludeIds.add(row['blocker_id'].toString());
      excludeIds.add(row['blocked_id'].toString());
    }

    // Over-fetch a bit so we can shuffle client-side for variety across
    // refreshes instead of always showing the same newest users first.
    final data = await _c
        .from('users')
        .select('id, username, profile_photo_url')
        .not('id', 'in', '(${excludeIds.join(',')})')
        .order('created_at', ascending: false)
        .limit(limit * 3);

    final users = (data as List).map((e) => RecommendedUser.fromMap(e as Map<String, dynamic>)).toList()..shuffle();
    return users.take(limit).toList();
  }

  /// "Add Friend" on the recommendations row. NollyJolly's social graph is a
  /// single-sided follow (no separate accept step), so sending a request
  /// simply follows the person — the button just reads "Requested" until
  /// the row refreshes.
  Future<void> sendFriendRequest(String targetId, String userId) async {
    await follow(targetId, userId);
    AnalyticsService.instance.firstActionCompleted(action: 'friend_request_sent');
  }
}

/// Creator monetization: eligibility check, opt-in toggle, and payout
/// PREFERENCES (never full account numbers — see MonetizationSettingsScreen
/// docs). Actual payouts are a manual, admin-reviewed process for now.
class MonetizationRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  Future<Map<String, dynamic>> checkEligibility() async {
    final result = await _c.rpc('check_monetization_eligibility');
    return Map<String, dynamic>.from(result as Map);
  }

  Future<void> setOptIn(bool optIn) => _c.rpc('set_monetization_opt_in', params: {'opt_in': optIn});

  Future<Map<String, dynamic>?> loadPayoutPreference(String userId) =>
      _c.from('user_payout_preferences').select().eq('user_id', userId).maybeSingle();

  Future<void> savePayoutPreference({
    required String userId,
    required String provider,
    required String holderName,
    required String maskedReference,
  }) =>
      _c.from('user_payout_preferences').upsert({
        'user_id': userId,
        'provider': provider,
        'holder_name': holderName,
        'masked_reference': maskedReference,
      });

  /// Admin/mod only (RLS-enforced): payout preferences awaiting manual
  /// review, newest first, with the requesting user's basic info embedded.
  Future<List<Map<String, dynamic>>> pendingPayoutReviews() async {
    final result = await _c
        .from('user_payout_preferences')
        .select('*, users(username, email, monetization_status)')
        .eq('status', 'pending_review')
        .order('updated_at', ascending: true);
    return List<Map<String, dynamic>>.from(result as List);
  }

  /// Admin/mod only: sets the payout preference's review status and, on
  /// approval, flips the user's overall monetization_status to approved so
  /// ads actually start showing. Rejecting a payout leaves opt-in as-is but
  /// marks monetization_status rejected so the UI reflects it needs fixing.
  Future<void> reviewPayout({
    required String userId,
    required String status,
    String? notes,
  }) async {
    await _c.from('user_payout_preferences').update({
      'status': status,
      if (notes != null) 'notes': notes,
    }).eq('user_id', userId);
    await _c.from('users').update({
      'monetization_status': status == 'approved' ? 'approved' : 'rejected',
    }).eq('id', userId);
  }
  /// Server validates eligibility itself (never trusts the client), so
  /// this is safe to call speculatively whenever an ad card actually
  /// renders — it silently no-ops if the post's author turns out not to
  /// be an approved, opted-in creator.
  Future<void> logAdImpression(String postId) =>
      _c.rpc('log_ad_impression', params: {'p_post_id': postId});
}

class PostRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  /// Syncs a *pending* (not-yet-fully-published) post's core fields to
  /// what the composer currently holds. Used only when resuming a publish
  /// after createPost() already succeeded in an earlier attempt — createPost
  /// itself is skipped on resume (see _pendingPostId in create_post_screen.dart),
  /// so if the user edited text/tags/visibility before retrying, this is
  /// what keeps the post row in sync with the composer instead of
  /// silently publishing the stale first-attempt content.
  ///
  /// Deliberately NOT the same as [editPost]: this isn't a real edit of a
  /// published post, so it must not write post_edit_history or bump
  /// edited_at/edit_count.
  Future<void> updatePendingPost(
    String postId, {
    required String textContent,
    required String visibility,
    required List<String> tags,
    required List<String> mentionedUserIds,
    required List<String> mentionedUsernames,
    bool isSensitive = false,
  }) =>
      _c.from('posts').update({
        'text_content': textContent,
        'visibility': visibility,
        'tags': tags,
        'mentioned_user_ids': mentionedUserIds,
        'mentioned_usernames': mentionedUsernames,
        'is_sensitive': isSensitive,
      }).eq('id', postId);

  /// Marks a post's row as fully published — the one explicit point
  /// where the client asserts "everything succeeded" (see migration 097).
  /// Until this is called, the post stays invisible to every feed/
  /// profile/search read (publish_status defaults to 'publishing' from
  /// createPost() below) even though the row already exists, so a slow
  /// or failed media upload can never be visible as a normal completed
  /// post. SECURITY DEFINER on the server side re-checks author_id, so
  /// this can't be used to publish someone else's pending post.
  Future<void> finalizePost(String postId) => _c.rpc('finalize_post', params: {'p_post_id': postId});

  Future<Map<String, dynamic>> createPost(Map<String, dynamic> payload) async {
    try {
      final created = await _c.from('posts').insert(payload).select().single();
      AnalyticsService.instance.postCreated(
        postId: created['id'].toString(),
        communityId: created['community_id']?.toString(),
      );
      return created;
    } on PostgrestException catch (e) {
      if (e.code == 'P0001' && (e.message).toLowerCase().contains('duplicate post')) {
        final authorId = payload['author_id'];
        final textContent = payload['text_content'];
        if (authorId != null && textContent != null) {
          final existing = await _c
              .from('posts')
              .select()
              .eq('author_id', authorId)
              .eq('text_content', textContent)
              .eq('is_removed', false)
              .order('created_at', ascending: false)
              .limit(1)
              .maybeSingle();
          if (existing != null) {
            return existing;
          }
        }
      }
      rethrow;
    }
  }

  /// Edits an author's own post text/tags/visibility. Snapshots the
  /// pre-edit state to post_edit_history first (admin-visible via RLS —
  /// see migration 031), then applies the update and bumps edited_at /
  /// edit_count so the UI can show an "Edited" indicator.
  Future<void> editPost(
    String postId, {
    required String textContent,
    List<String>? tags,
    String? visibility,
  }) async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) throw StateError('Must be signed in to edit a post.');

    final current = await _c.from('posts').select('text_content, edit_count').eq('id', postId).single();

    await _c.from('post_edit_history').insert({
      'post_id': postId,
      'editor_id': uid,
      'previous_text_content': current['text_content'],
    });

    await _c.from('posts').update({
      'text_content': textContent,
      if (tags != null) 'tags': tags,
      if (visibility != null) 'visibility': visibility,
      'edited_at': DateTime.now().toIso8601String(),
      'edit_count': ((current['edit_count'] as int?) ?? 0) + 1,
    }).eq('id', postId);
  }

  Future<List<Map<String, dynamic>>> editHistory(String postId) async {
    final rows = await _c
        .from('post_edit_history')
        .select()
        .eq('post_id', postId)
        .order('edited_at', ascending: false);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<void> deletePost(String postId) => _c.from('posts').delete().eq('id', postId);

  Future<void> archivePost(String postId) =>
      _c.from('posts').update({'archived_at': DateTime.now().toIso8601String()}).eq('id', postId);

  Future<void> unarchivePost(String postId) => _c.from('posts').update({'archived_at': null}).eq('id', postId);

  Future<List<PostModel>> archivedPosts(String userId) async {
    final data = await _c
        .from('posts')
        .select('*, users!posts_author_id_fkey(username, profile_photo_url), post_media(media_url, media_type)')
        .eq('author_id', userId)
        .eq('is_removed', false)
        .not('archived_at', 'is', null)
        .order('archived_at', ascending: false);
    return (data as List).map((e) => PostModel.fromMap(e)).toList();
  }

  Future<void> pinPost(String postId) =>
      _c.from('posts').update({'is_pinned': true, 'pinned_at': DateTime.now().toIso8601String()}).eq('id', postId);

  Future<void> unpinPost(String postId) =>
      _c.from('posts').update({'is_pinned': false, 'pinned_at': null}).eq('id', postId);

  // ---- Polls (Step 7) ----

  Future<void> createPoll(
    String postId, {
    required String question,
    required List<String> options,
    bool allowMultiple = false,
    bool isAnonymous = true,
    DateTime? expiresAt,
  }) async {
    final poll = await _c
        .from('polls')
        .insert({
          'post_id': postId,
          'question': question,
          'allow_multiple': allowMultiple,
          'is_anonymous': isAnonymous,
          'expires_at': expiresAt?.toIso8601String(),
        })
        .select('id')
        .single();
    await _c.from('poll_options').insert([
      for (var i = 0; i < options.length; i++) {'poll_id': poll['id'], 'option_text': options[i], 'position': i},
    ]);
  }

  /// Returns the poll, its options (with live vote counts), and whether
  /// [userId] has voted for each option — everything the poll card needs
  /// in one round trip.
  Future<Map<String, dynamic>?> getPollForPost(String postId, {String? userId}) async {
    final poll = await _c.from('polls').select().eq('post_id', postId).maybeSingle();
    if (poll == null) return null;
    final options = await _c.from('poll_options').select().eq('poll_id', poll['id']).order('position');
    final votes = await _c.from('poll_votes').select('option_id, user_id').eq('poll_id', poll['id']);
    final voteList = (votes as List).cast<Map<String, dynamic>>();
    return {
      ...poll,
      'options': (options as List).map((o) {
        final optionVotes = voteList.where((v) => v['option_id'] == o['id']);
        return {
          ...o as Map<String, dynamic>,
          'vote_count': optionVotes.length,
          'voted_by_me': userId != null && optionVotes.any((v) => v['user_id'] == userId),
        };
      }).toList(),
      'total_votes': voteList.map((v) => v['user_id']).toSet().length,
    };
  }

  Future<void> votePoll({required String pollId, required String optionId, required String userId, required bool allowMultiple}) async {
    if (!allowMultiple) {
      await _c.from('poll_votes').delete().eq('poll_id', pollId).eq('user_id', userId);
    }
    await _c.from('poll_votes').insert({'poll_id': pollId, 'option_id': optionId, 'user_id': userId});
  }

  Future<void> unvotePollOption({required String pollId, required String optionId, required String userId}) =>
      _c.from('poll_votes').delete().eq('poll_id', pollId).eq('option_id', optionId).eq('user_id', userId);

  // ---- Events (Step 8) ----

  Future<void> createEvent(
    String postId, {
    required String title,
    String? description,
    required DateTime startsAt,
    DateTime? endsAt,
    String timezone = 'Asia/Kathmandu',
    String? locationText,
    double? locationLat,
    double? locationLng,
    String? onlineUrl,
  }) {
    return _c.from('events').insert({
      'post_id': postId,
      'title': title,
      'description': description,
      'starts_at': startsAt.toIso8601String(),
      'ends_at': endsAt?.toIso8601String(),
      'timezone': timezone,
      'location_text': locationText,
      'location_lat': locationLat,
      'location_lng': locationLng,
      'online_url': onlineUrl,
    });
  }

  Future<Map<String, dynamic>?> getEventForPost(String postId, {String? userId}) async {
    final event = await _c.from('events').select().eq('post_id', postId).maybeSingle();
    if (event == null) return null;
    final rsvps = await _c.from('event_rsvps').select('status, user_id').eq('event_id', event['id']);
    final rsvpList = (rsvps as List).cast<Map<String, dynamic>>();
    return {
      ...event,
      'going_count': rsvpList.where((r) => r['status'] == 'going').length,
      'interested_count': rsvpList.where((r) => r['status'] == 'interested').length,
      'my_status': userId == null ? null : rsvpList.firstWhere((r) => r['user_id'] == userId, orElse: () => const {})['status'],
    };
  }

  Future<void> setEventRsvp({required String eventId, required String userId, required String status}) {
    return _c.from('event_rsvps').upsert(
      {'event_id': eventId, 'user_id': userId, 'status': status, 'updated_at': DateTime.now().toIso8601String()},
      onConflict: 'event_id,user_id',
    );
  }

  Future<void> clearEventRsvp({required String eventId, required String userId}) =>
      _c.from('event_rsvps').delete().eq('event_id', eventId).eq('user_id', userId);

  /// Upserts the caller's single in-progress draft for [communityId] (null
  /// means "main feed composer"). One draft per user+community is enough
  /// for now — multiple concurrent drafts per surface can come later if
  /// requested.
  Future<void> saveDraft({
    required String userId,
    String? communityId,
    required String textContent,
    List<String> tags = const [],
    String visibility = 'public',
    // Only overwritten when explicitly passed a value (including null to
    // clear it after a resumed post finishes). Callers that don't know
    // about the pending post (the plain text-autosave path) omit this so
    // they never accidentally erase one that's already recorded.
    Object? pendingPostId = _unset,
  }) async {
    var existingQuery = _c.from('post_drafts').select('id').eq('user_id', userId);
    existingQuery = communityId == null
        ? existingQuery.isFilter('community_id', null)
        : existingQuery.eq('community_id', communityId);
    final existing = await existingQuery.maybeSingle();

    final row = {
      'user_id': userId,
      'community_id': communityId,
      'text_content': textContent,
      'tags': tags,
      'visibility': visibility,
      'updated_at': DateTime.now().toIso8601String(),
      if (!identical(pendingPostId, _unset)) 'pending_post_id': pendingPostId,
    };

    if (existing == null) {
      await _c.from('post_drafts').insert(row);
    } else {
      await _c.from('post_drafts').update(row).eq('id', existing['id']);
    }
  }

  static const _unset = Object();

  Future<Map<String, dynamic>?> loadDraft({required String userId, String? communityId}) {
    var q = _c.from('post_drafts').select().eq('user_id', userId);
    q = communityId == null ? q.isFilter('community_id', null) : q.eq('community_id', communityId);
    return q.maybeSingle();
  }

  Future<void> deleteDraft({required String userId, String? communityId}) async {
    var q = _c.from('post_drafts').delete().eq('user_id', userId);
    q = communityId == null ? q.isFilter('community_id', null) : q.eq('community_id', communityId);
    await q;
  }
  Future<void> addComment(Map<String, dynamic> payload) async {
    await _c.from('post_comments').insert(payload);
    final postId = payload['post_id']?.toString();
    if (postId != null) AnalyticsService.instance.commentCreated(postId: postId);
  }
  Future<UploadedPostImage> uploadPostImage(String postId, XFile file) async {
    final mediaService = MediaUploadService();
    final prepared = await mediaService.preparePostImage(file);
    return mediaService.uploadPostImage(postId: postId, image: prepared);
  }

  Future<String> uploadPostVideo(String postId, XFile file) async {
    final mediaService = MediaUploadService();
    final prepared = await mediaService.preparePostVideo(file);
    return mediaService.uploadPostVideo(postId: postId, video: prepared);
  }

  /// [file] is a `file_picker` PlatformFile picked with `withData: true`.
  Future<String> uploadPostAudio(String postId, PlatformFile file) async {
    MediaUploadService.assertFileWithinLimit(file, MediaUploadService.maxAudioBytes, 'Audio file');
    final ext = (file.extension ?? 'mp3').toLowerCase();
    return MediaUploadService().uploadPostBinary(
      postId: postId,
      kind: 'audio',
      bytes: file.bytes!,
      contentType: _audioContentType(ext),
      fileExtension: ext,
    );
  }

  Future<String> uploadPostDocument(String postId, PlatformFile file) async {
    MediaUploadService.assertFileWithinLimit(file, MediaUploadService.maxDocumentBytes, 'Document');
    final ext = (file.extension ?? 'pdf').toLowerCase();
    return MediaUploadService().uploadPostBinary(
      postId: postId,
      kind: 'document',
      bytes: file.bytes!,
      contentType: _documentContentType(ext),
      fileExtension: ext,
    );
  }

  String _audioContentType(String ext) => switch (ext) {
        'mp3' => 'audio/mpeg',
        'm4a' || 'aac' => 'audio/aac',
        'wav' => 'audio/wav',
        _ => 'audio/mp4',
      };

  String _documentContentType(String ext) => switch (ext) {
        'pdf' => 'application/pdf',
        'doc' => 'application/msword',
        _ => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      };

  /// [mediaType] is `'image'` or `'video'` — matches the `post_media`
  /// table's `media_type` enum. A post carries at most one media item, so
  /// this clears any existing row of the same type before inserting (keeps
  /// a retried publish idempotent instead of accumulating duplicates).
  Future<void> addPostMedia(String postId, String mediaUrl, {String mediaType = 'image'}) async {
    await _c.from('post_media').delete().eq('post_id', postId).eq('media_type', mediaType);
    await _c.from('post_media').insert({'post_id': postId, 'media_type': mediaType, 'media_url': mediaUrl});
  }
}

/// Backs Step 10 (Scheduled Posts). Rows live in `scheduled_posts` and are
/// promoted to real `posts` rows by the `publish_scheduled_posts()` cron
/// job server-side (migration 035) — this repository only ever
/// creates/edits/cancels the *scheduled_posts* row, it never touches
/// `posts` directly.
class ScheduledPostRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  /// [scheduledAt] must be a UTC-normalized DateTime (pass `.toUtc()`);
  /// [clientTimezone] is stored purely for display (e.g. "9:00 AM NPT").
  Future<ScheduledPostModel> create({
    required String userId,
    required String textContent,
    required DateTime scheduledAt,
    required String clientTimezone,
    String? communityId,
    List<String> tags = const [],
    String visibility = 'public',
    String contentType = 'text',
    String? location,
    double? locationLat,
    double? locationLng,
    String? feeling,
    List<Map<String, dynamic>> media = const [],
  }) async {
    final row = await _c
        .from('scheduled_posts')
        .insert({
          'user_id': userId,
          'community_id': communityId,
          'text_content': textContent,
          'tags': tags,
          'visibility': visibility,
          'content_type': contentType,
          'location': location,
          'location_lat': locationLat,
          'location_lng': locationLng,
          'feeling': feeling,
          'media': media,
          'scheduled_at': scheduledAt.toUtc().toIso8601String(),
          'client_timezone': clientTimezone,
        })
        .select()
        .single();
    return ScheduledPostModel.fromMap(row);
  }

  Future<List<ScheduledPostModel>> listUpcoming(String userId) async {
    final rows = await _c
        .from('scheduled_posts')
        .select()
        .eq('user_id', userId)
        .eq('status', 'pending')
        .order('scheduled_at', ascending: true);
    return (rows as List).map((r) => ScheduledPostModel.fromMap(r as Map<String, dynamic>)).toList();
  }

  /// Only allowed while the row is still 'pending' — enforced both here
  /// (better error message) and server-side by trg_scheduled_posts_editable
  /// (source of truth, in case of a race).
  Future<void> reschedule(String id, DateTime newScheduledAt, {required String clientTimezone}) async {
    await _c.from('scheduled_posts').update({
      'scheduled_at': newScheduledAt.toUtc().toIso8601String(),
      'client_timezone': clientTimezone,
    }).eq('id', id);
  }

  Future<void> updateContent(
    String id, {
    String? textContent,
    List<String>? tags,
    String? visibility,
  }) async {
    await _c.from('scheduled_posts').update({
      if (textContent != null) 'text_content': textContent,
      if (tags != null) 'tags': tags,
      if (visibility != null) 'visibility': visibility,
    }).eq('id', id);
  }

  Future<void> cancel(String id) async {
    await _c.from('scheduled_posts').update({'status': 'cancelled'}).eq('id', id);
  }

  /// Uploads media for a not-yet-published scheduled post. Reuses the same
  /// storage path scheme as real posts (postId-keyed folder) — the
  /// scheduled_posts row id doubles as that key since there's no post id
  /// yet, which is safe because storage paths are just namespacing, not an
  /// FK constraint.
  Future<UploadedPostImage> uploadImage(String scheduledPostId, XFile file) async {
    final mediaService = MediaUploadService();
    final prepared = await mediaService.preparePostImage(file);
    return mediaService.uploadPostImage(postId: scheduledPostId, image: prepared);
  }

  Future<String> uploadVideo(String scheduledPostId, XFile file) async {
    final mediaService = MediaUploadService();
    final prepared = await mediaService.preparePostVideo(file);
    return mediaService.uploadPostVideo(postId: scheduledPostId, video: prepared);
  }

  Future<String> uploadAudio(String scheduledPostId, PlatformFile file) async {
    MediaUploadService.assertFileWithinLimit(file, MediaUploadService.maxAudioBytes, 'Audio file');
    final ext = (file.extension ?? 'mp3').toLowerCase();
    return MediaUploadService().uploadPostBinary(
      postId: scheduledPostId,
      kind: 'audio',
      bytes: file.bytes!,
      contentType: PostRepository()._audioContentType(ext),
      fileExtension: ext,
    );
  }

  Future<String> uploadDocument(String scheduledPostId, PlatformFile file) async {
    MediaUploadService.assertFileWithinLimit(file, MediaUploadService.maxDocumentBytes, 'Document');
    final ext = (file.extension ?? 'pdf').toLowerCase();
    return MediaUploadService().uploadPostBinary(
      postId: scheduledPostId,
      kind: 'document',
      bytes: file.bytes!,
      contentType: PostRepository()._documentContentType(ext),
      fileExtension: ext,
    );
  }

  Future<void> attachMedia(String id, List<Map<String, dynamic>> media) async {
    await _c.from('scheduled_posts').update({'media': media}).eq('id', id);
  }
}

class ModerationRepository {
  SupabaseClient get _c => SupabaseConfig.client;
  /// Returns the new report's id so a caller (e.g. the report form) can
  /// immediately attach evidence via [uploadAndAddEvidence], which FKs to
  /// this row.
  Future<String> report(Map<String, dynamic> payload) async {
    final row = await _c.from('reports').insert(payload).select('id').single();
    return row['id'].toString();
  }
  Future<List<Map<String, dynamic>>> openReports() async => ((await _c.from('reports').select().eq('status', 'open').order('created_at')) as List).cast<Map<String, dynamic>>();
  Future<void> removePost(String postId, {String? reportId}) => _c.rpc('soft_remove_post', params: {
        'post_id': postId,
        'report_id': reportId,
      });
  Future<void> suspendUser(String userId, {String? reportId, int? durationDays, String? note}) => _c.rpc('suspend_user', params: {
        'target_user_id': userId,
        'report_id': reportId,
        'note': note,
        'duration_days': durationDays,
      });
  Future<void> resolveReport(String reportId) => _c.rpc('resolve_report', params: {'report_id': reportId});

  // ---- Phase 6: Community Moderation ----

  /// The 14 required report categories, in display order.
  static const List<String> reportCategories = [
    'spam',
    'fake_account',
    'harassment',
    'hate_speech',
    'violence',
    'terrorism',
    'child_abuse',
    'adult_content',
    'copyright',
    'scam',
    'impersonation',
    'self_harm',
    'drugs',
    'other',
  ];

  static const Map<String, String> reportCategoryLabels = {
    'spam': 'Spam',
    'fake_account': 'Fake account',
    'harassment': 'Harassment',
    'hate_speech': 'Hate speech',
    'violence': 'Violence',
    'terrorism': 'Terrorism',
    'child_abuse': 'Child abuse',
    'adult_content': 'Adult content',
    'copyright': 'Copyright',
    'scam': 'Scam',
    'impersonation': 'Impersonation',
    'self_harm': 'Self harm',
    'drugs': 'Drugs',
    'other': 'Other',
  };

  Future<void> issueWarning(String userId, {String? reportId, String? note}) => _c.rpc('issue_warning', params: {
        'target_user_id': userId,
        'report_id': reportId,
        'note': note,
      });

  Future<void> addStrike(String userId, {String? reportId, String? note, int severity = 1}) => _c.rpc('add_strike', params: {
        'target_user_id': userId,
        'report_id': reportId,
        'note': note,
        'severity': severity,
      });

  Future<void> banUser(String userId, {String? reportId, String? note}) => _c.rpc('ban_user', params: {
        'target_user_id': userId,
        'report_id': reportId,
        'note': note,
      });

  Future<void> reinstateUser(String userId, {String? note}) => _c.rpc('reinstate_user', params: {
        'target_user_id': userId,
        'note': note,
      });

  Future<String> submitAppeal(String actionId, String message) async =>
      (await _c.rpc('submit_appeal', params: {'action_id': actionId, 'message': message})).toString();

  Future<void> reviewAppeal(String appealId, String decision, {String? resolutionNote}) => _c.rpc('review_appeal', params: {
        'appeal_id': appealId,
        'decision': decision,
        'resolution_note': resolutionNote,
      });

  Future<List<Map<String, dynamic>>> pendingAppeals() async =>
      ((await _c.from('moderation_appeals').select('*, users!moderation_appeals_user_id_fkey(username, email), moderation_actions!moderation_appeals_action_id_fkey(action, note, created_at)').eq('status', 'pending').order('created_at')) as List).cast<Map<String, dynamic>>();

  Future<List<Map<String, dynamic>>> myAppeals() async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) return const [];
    return ((await _c.from('moderation_appeals').select().eq('user_id', uid).order('created_at', ascending: false)) as List).cast<Map<String, dynamic>>();
  }

  /// Actions taken against the current user (so they know what they can appeal).
  Future<List<Map<String, dynamic>>> myModerationActions() async {
    final uid = SupabaseConfig.currentUserId;
    if (uid == null) return const [];
    return ((await _c.from('moderation_actions').select().eq('target_user_id', uid).order('created_at', ascending: false)) as List).cast<Map<String, dynamic>>();
  }

  Future<String> addModeratorNote({required String targetType, required String targetId, required String note}) async =>
      (await _c.rpc('add_moderator_note', params: {'target_type': targetType, 'target_id': targetId, 'note': note})).toString();

  Future<List<Map<String, dynamic>>> moderatorNotesFor({String? targetUserId, String? targetPostId}) async {
    var q = _c.from('moderator_notes').select();
    if (targetUserId != null) q = q.eq('target_user_id', targetUserId);
    if (targetPostId != null) q = q.eq('target_post_id', targetPostId);
    return ((await q.order('created_at', ascending: false)) as List).cast<Map<String, dynamic>>();
  }

  Future<String> addEvidence({required String reportId, required String fileUrl, String? fileType, String? description}) async =>
      (await _c.rpc('add_evidence', params: {
        'report_id': reportId,
        'file_url': fileUrl,
        'file_type': fileType,
        'description': description,
      })).toString();

  Future<List<Map<String, dynamic>>> evidenceFor(String reportId) async =>
      ((await _c.from('moderation_evidence').select().eq('report_id', reportId).order('created_at')) as List).cast<Map<String, dynamic>>();

  /// Phase 10 closeout — Item 2: the report queue previously rendered no
  /// post content at all, which meant a reported poll or event showed up
  /// completely blank (their user-supplied text lives in polls/events, not
  /// posts.text_content). This resolves a display-ready preview for any
  /// content_type so a moderator can actually see what was reported.
  Future<Map<String, dynamic>?> reportedContentPreview(String postId) async {
    final post = await _c.from('posts').select('content_type, text_content, is_sensitive, ai_moderation_status').eq('id', postId).maybeSingle();
    if (post == null) return null;
    final contentType = post['content_type']?.toString();

    if (contentType == 'poll') {
      final poll = await _c.from('polls').select('question, poll_options(option_text)').eq('post_id', postId).maybeSingle();
      return {
        ...post,
        'preview_title': poll?['question'],
        'preview_options': ((poll?['poll_options'] as List?) ?? const []).map((o) => o['option_text']?.toString() ?? '').toList(),
      };
    }
    if (contentType == 'event') {
      final event = await _c.from('events').select('title, description').eq('post_id', postId).maybeSingle();
      return {...post, 'preview_title': event?['title'], 'preview_body': event?['description']};
    }
    return {...post, 'preview_body': post['text_content']};
  }

  /// Uploads an evidence screenshot to the private `moderation-evidence`
  /// bucket and records it via [addEvidence]. `file_url` on the row stores
  /// the storage **path** (bucket is private, unlike post-media/avatars),
  /// so viewing it later goes through [evidenceSignedUrl].
  Future<void> uploadAndAddEvidence({
    required String reportId,
    required String uploaderId,
    required XFile image,
    String? description,
  }) async {
    final path = await MediaUploadService().uploadEvidenceImage(reportId: reportId, uploaderId: uploaderId, image: image);
    await addEvidence(reportId: reportId, fileUrl: path, fileType: 'image', description: description);
  }

  Future<String> evidenceSignedUrl(String path) => MediaUploadService().createEvidenceSignedUrl(path);

  Future<List<Map<String, dynamic>>> keywordFilters() async =>
      ((await _c.from('keyword_filters').select().eq('is_active', true).order('created_at', ascending: false)) as List).cast<Map<String, dynamic>>();

  Future<void> addKeywordFilter({required String keyword, String category = 'other', String severity = 'flag'}) => _c.rpc('add_keyword_filter', params: {
        'keyword': keyword,
        'category': category,
        'severity': severity,
      });

  Future<void> removeKeywordFilter(String filterId) => _c.rpc('remove_keyword_filter', params: {'filter_id': filterId});

  Future<List<Map<String, dynamic>>> flaggedMedia() async =>
      ((await _c.from('media_moderation_flags').select().eq('status', 'flagged').order('created_at')) as List).cast<Map<String, dynamic>>();

  Future<List<Map<String, dynamic>>> pendingMediaQueue() async =>
      ((await _c.from('media_moderation_flags').select().eq('status', 'pending').order('created_at')) as List).cast<Map<String, dynamic>>();

  Future<void> recordMediaModerationResult(String flagId, String status, {String? provider}) => _c.rpc('record_media_moderation_result', params: {
        'flag_id': flagId,
        'new_status': status,
        'provider': provider,
      });

  /// Mod-facing user search — unlike [FeedRepository.searchUsersByUsername]
  /// (used for the tag-friends picker), this pulls the fields a moderator
  /// actually needs to act on a user directly: strike count, current
  /// status, and suspension expiry. Powers the "Look up user" tab, which
  /// closes the gap where mods could previously only warn/strike/suspend/
  /// ban from inside an open report.
  Future<List<Map<String, dynamic>>> lookupUsers(String query, {int limit = 20}) async {
    if (query.trim().isEmpty) return const [];
    final rows = await _c
        .from('users')
        .select('id, username, email, profile_photo_url, role, status, strike_count, suspended_until')
        .ilike('username', '%${query.trim()}%')
        .limit(limit);
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// Single-user status lookup by id (vs. [lookupUsers], which searches by
  /// username) — used for the strike-count badge next to a reported user.
  Future<Map<String, dynamic>?> userStatus(String userId) async {
    final rows = await _c.from('users').select('id, strike_count, status').eq('id', userId).limit(1);
    final list = List<Map<String, dynamic>>.from(rows as List);
    return list.isEmpty ? null : list.first;
  }

  Future<Map<String, dynamic>> dashboardSummary() async {
    final rows = await _c.rpc('moderation_dashboard_summary');
    final list = (rows as List).cast<Map<String, dynamic>>();
    return list.isEmpty
        ? {'open_reports': 0, 'pending_appeals': 0, 'flagged_media': 0, 'suspended_users': 0, 'banned_users': 0}
        : list.first;
  }

  // -- Page review reports (Step 10, migration 082) --------------------------
  //
  // Deliberately separate from [openReports]/the `reports` table: reviews
  // are reported through `page_review_reports`, which is site-moderator-only
  // by RLS (074's page_reports precedent — a page's own team can never see
  // or resolve a report against its own reviews). Pulls the review body and
  // page name inline so a moderator doesn't have to jump screens to see
  // what's actually being reported.

  Future<List<Map<String, dynamic>>> pageReviewReportQueue({String status = 'pending'}) async {
    final rows = await _c
        .from('page_review_reports')
        .select('*, review:page_reviews(id, rating, title, body, status, user_id), page:pages(id, name, username), '
            'reporter:users!page_review_reports_reporter_id_fkey(id, username)')
        .eq('status', status)
        .order('created_at', ascending: true);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<void> resolvePageReviewReport(String reportId, {required String resolution, bool removeReview = false}) =>
      _c.rpc('resolve_page_review_report', params: {
        'p_report_id': reportId,
        'p_resolution': resolution,
        'p_remove_review': removeReview,
      });
}

class BetaOpsRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  Future<List<Map<String, dynamic>>> feedback() async {
    final rows = await _c.from('beta_feedback').select('*, users!beta_feedback_user_id_fkey(username, email)').order('created_at', ascending: false).limit(100);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  Future<void> reviewFeedback(String feedbackId, {required String tag, required String status, String? notes}) => _c.rpc('review_beta_feedback', params: {
        'feedback_id': feedbackId,
        'feedback_tag': tag,
        'feedback_status': status,
        'notes': notes,
      });
}

class StoryRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  Future<List<StoryFeedEntry>> storyFeed(String userId) async {
    final data = await _c.rpc('get_story_feed', params: {'p_user_id': userId});
    return (data as List).map((e) => StoryFeedEntry.fromMap(Map<String, dynamic>.from(e))).toList();
  }

  Future<List<StoryModel>> storiesFor(String authorId) async {
    final data = await _c
        .from('stories')
        .select()
        .eq('author_id', authorId)
        .gt('expires_at', DateTime.now().toIso8601String())
        // A story row is inserted with media_url = '' before its upload
        // starts (see story_bar.dart) and only committed with a real URL
        // once the upload succeeds. If the app died mid-upload before the
        // rollback ran, this excludes the leftover placeholder so the
        // viewer never tries to render a broken/empty story.
        .neq('media_url', '')
        .order('created_at', ascending: true);
    return (data as List).map((e) => StoryModel.fromMap(Map<String, dynamic>.from(e))).toList();
  }

  Future<void> markViewed(String storyId) => _c.rpc('mark_story_viewed', params: {'p_story_id': storyId});

  Future<List<StoryAudioTrack>> audioTracks() async {
    final data = await _c.from('story_audio_tracks').select().eq('is_active', true).order('created_at', ascending: false);
    return (data as List).map((e) => StoryAudioTrack.fromMap(Map<String, dynamic>.from(e))).toList();
  }

  Future<Map<String, dynamic>> createStory({
    required String mediaUrl,
    required String mediaType,
    String? audioTrackId,
    String? audioUrl,
    String? audioTitle,
    bool muteOriginalAudio = false,
  }) =>
      _c
          .from('stories')
          .insert({
            'media_url': mediaUrl,
            'media_type': mediaType,
            'audio_track_id': audioTrackId,
            'audio_url': audioUrl,
            'audio_title': audioTitle,
            'mute_original_audio': muteOriginalAudio,
          })
          .select()
          .single();

  Future<void> deleteStory(String storyId) => _c.from('stories').delete().eq('id', storyId);
}

class PrivacyRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  /// Records a consent decision (privacy policy, terms, cookie/storage,
  /// data processing, marketing). Always inserts a new row — consent
  /// history is append-only so we can prove what was agreed to and when.
  Future<void> recordConsent({
    required String consentType,
    required String policyVersion,
    required bool granted,
    Map<String, dynamic> metadata = const {},
  }) =>
      _c.from('consent_records').insert({
        'user_id': SupabaseConfig.currentUserId,
        'consent_type': consentType,
        'policy_version': policyVersion,
        'granted': granted,
        'metadata': metadata,
      });

  Future<List<Map<String, dynamic>>> consentHistory() async =>
      ((await _c.from('consent_records').select().order('recorded_at', ascending: false)) as List)
          .cast<Map<String, dynamic>>();

  /// Latest decision per consent type, e.g. to check whether the user has
  /// already accepted the current privacy policy version.
  Future<Map<String, dynamic>?> latestConsent(String consentType) async {
    final rows = await _c
        .from('latest_consent')
        .select()
        .eq('user_id', SupabaseConfig.currentUserId!)
        .eq('consent_type', consentType)
        .limit(1);
    final list = rows as List;
    return list.isEmpty ? null : Map<String, dynamic>.from(list.first as Map);
  }

  /// Triggers the `data-export` edge function, which assembles the bundle
  /// synchronously and returns the updated request row (status 'ready' with
  /// a signed download URL in file_path, or 'failed' with error_message).
  /// Falls back to the request_data_export() RPC (fire-and-forget, status
  /// stays 'pending') if the function call itself fails — the request is
  /// still recorded either way.
  Future<Map<String, dynamic>> requestDataExport() async {
    try {
      final res = await _c.functions.invoke('data-export');
      final data = res.data;
      if (data is Map) return Map<String, dynamic>.from(data);
      if (data is String) return Map<String, dynamic>.from(jsonDecode(data) as Map);
    } catch (_) {
      // Fall through to the RPC below — the export can be retried/picked
      // up later even if the synchronous call failed (e.g. cold start
      // timeout on a large account).
    }
    final id = await _c.rpc('request_data_export');
    return {'id': id, 'status': 'pending'};
  }

  Future<List<Map<String, dynamic>>> exportRequests() async =>
      ((await _c.from('data_export_requests').select().order('requested_at', ascending: false)) as List)
          .cast<Map<String, dynamic>>();

  Future<String> requestAccountDeletion({String? reason, int graceDays = 14}) async {
    final id = await _c.rpc('request_account_deletion', params: {
      'p_reason': reason,
      'p_grace_days': graceDays,
    });
    return id as String;
  }

  Future<void> cancelAccountDeletion() => _c.rpc('cancel_account_deletion');

  Future<void> updatePrivacySettings(Map<String, dynamic> fields) =>
      _c.from('users').update(fields).eq('id', SupabaseConfig.currentUserId!);

  // Mute list — one-directional, not disclosed to the muted user.
  Future<void> muteUser(String userId) => _c.from('user_mutes').insert({
        'muter_id': SupabaseConfig.currentUserId,
        'muted_id': userId,
      });

  Future<void> unmuteUser(String userId) => _c
      .from('user_mutes')
      .delete()
      .eq('muter_id', SupabaseConfig.currentUserId!)
      .eq('muted_id', userId);

  Future<List<Map<String, dynamic>>> mutedUsers() async {
    final data = await _c
        .from('user_mutes')
        .select('muted_id, created_at, users!user_mutes_muted_id_fkey(username, profile_photo_url)')
        .eq('muter_id', SupabaseConfig.currentUserId!)
        .order('created_at', ascending: false);
    return (data as List).cast<Map<String, dynamic>>();
  }

  // Restrict list — one-directional and never disclosed to the restricted
  // user. Unlike mute/block, following stays untouched; only their
  // comments on the restrictor's posts become quietly hidden from others.
  Future<void> restrictUser(String userId) => _c.from('user_restricts').insert({
        'restrictor_id': SupabaseConfig.currentUserId,
        'restricted_id': userId,
      });

  Future<void> unrestrictUser(String userId) => _c
      .from('user_restricts')
      .delete()
      .eq('restrictor_id', SupabaseConfig.currentUserId!)
      .eq('restricted_id', userId);

  Future<bool> isRestricted(String userId) async {
    final row = await _c
        .from('user_restricts')
        .select('restrictor_id')
        .match({'restrictor_id': SupabaseConfig.currentUserId!, 'restricted_id': userId})
        .maybeSingle();
    return row != null;
  }

  Future<List<Map<String, dynamic>>> restrictedUsers() async {
    final data = await _c
        .from('user_restricts')
        .select('restricted_id, created_at, users!user_restricts_restricted_id_fkey(username, profile_photo_url)')
        .eq('restrictor_id', SupabaseConfig.currentUserId!)
        .order('created_at', ascending: false);
    return (data as List).cast<Map<String, dynamic>>();
  }
}

class LegalRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  Future<List<Map<String, dynamic>>> legalFrameworks() async =>
      ((await _c.from('legal_frameworks').select().eq('active', true)) as List).cast<Map<String, dynamic>>();

  /// Files a formal grievance/legal complaint — distinct from the
  /// lightweight peer-to-peer `reports` flow. Used for illegal content,
  /// privacy violations, defamation, etc.
  Future<String> fileComplaint({
    required String complaintType,
    required String description,
    String? legalBasisCode,
    String? targetPostId,
    String? targetUserId,
    List<String> evidenceUrls = const [],
  }) async {
    final row = await _c
        .from('legal_complaints')
        .insert({
          'complainant_id': SupabaseConfig.currentUserId,
          'complaint_type': complaintType,
          'legal_basis_code': legalBasisCode,
          'description': description,
          'target_post_id': targetPostId,
          'target_user_id': targetUserId,
          'evidence_urls': evidenceUrls,
        })
        .select('id')
        .single();
    return row['id'] as String;
  }

  Future<List<Map<String, dynamic>>> myComplaints() async =>
      ((await _c.from('legal_complaints').select().order('created_at', ascending: false)) as List)
          .cast<Map<String, dynamic>>();

  Future<String> fileAppeal({
    required String statement,
    String? moderationActionId,
    String? contentRemovalActionId,
    String? legalComplaintId,
  }) async {
    final row = await _c
        .from('user_appeals')
        .insert({
          'appellant_id': SupabaseConfig.currentUserId,
          'statement': statement,
          'moderation_action_id': moderationActionId,
          'content_removal_action_id': contentRemovalActionId,
          'legal_complaint_id': legalComplaintId,
        })
        .select('id')
        .single();
    return row['id'] as String;
  }

  Future<List<Map<String, dynamic>>> myAppeals() async =>
      ((await _c.from('user_appeals').select().order('created_at', ascending: false)) as List)
          .cast<Map<String, dynamic>>();

  Future<String> submitVerification({required String idDocumentType, required String idDocumentUrl}) async {
    final row = await _c
        .from('user_verification_requests')
        .insert({
          'user_id': SupabaseConfig.currentUserId,
          'id_document_type': idDocumentType,
          'id_document_url': idDocumentUrl,
        })
        .select('id')
        .single();
    return row['id'] as String;
  }

  // --- Admin legal dashboard ---
  Future<List<Map<String, dynamic>>> adminComplaints({String? status}) async {
    var q = _c.from('legal_complaints').select('*, users!legal_complaints_complainant_id_fkey(username)');
    final data = await (status == null ? q : q.eq('status', status)).order('created_at', ascending: false);
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<void> updateComplaintStatus(String complaintId, {required String status, String? resolutionNotes, String? assignedAdminId}) =>
      _c.from('legal_complaints').update({
        'status': status,
        if (resolutionNotes != null) 'resolution_notes': resolutionNotes,
        if (assignedAdminId != null) 'assigned_admin_id': assignedAdminId,
      }).eq('id', complaintId);

  /// Removes a post for a legal reason and logs it to content_removal_actions
  /// (the legal-specific audit trail — distinct from moderation_actions,
  /// since this needs a legal_basis_code and is reportable to regulators).
  /// Reuses the existing soft_remove_post RPC to actually flag the post,
  /// rather than duplicating that logic.
  Future<void> recordContentRemoval({
    String? complaintId,
    required String postId,
    required String reason,
    String? legalBasisCode,
  }) async {
    await _c.rpc('soft_remove_post', params: {
      'post_id': postId,
      'report_id': null,
      'note': complaintId == null ? reason : 'Legal complaint $complaintId: $reason',
    });
    await _c.from('content_removal_actions').insert({
      'complaint_id': complaintId,
      'post_id': postId,
      'removed_by': SupabaseConfig.currentUserId,
      'reason': reason,
      'legal_basis_code': legalBasisCode,
    });
  }

  Future<List<Map<String, dynamic>>> adminAppeals({String? status}) async {
    var q = _c.from('user_appeals').select('*, users!user_appeals_appellant_id_fkey(username)');
    final data = await (status == null ? q : q.eq('status', status)).order('created_at', ascending: false);
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<void> resolveAppeal(String appealId, {required String status, String? reviewNotes}) =>
      _c.from('user_appeals').update({
        'status': status,
        'review_notes': reviewNotes,
        'reviewed_by': SupabaseConfig.currentUserId,
        'resolved_at': DateTime.now().toIso8601String(),
      }).eq('id', appealId);

  Future<List<Map<String, dynamic>>> legalDataRequests({String? status}) async {
    var q = _c.from('legal_data_requests').select();
    final data = await (status == null ? q : q.eq('status', status)).order('received_at', ascending: false);
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<void> logLegalDataRequest({
    required String requestingAuthority,
    required String requestDetails,
    String? authorityContact,
    String? legalBasisCode,
    String? referenceNumber,
    String? targetUserId,
  }) =>
      _c.from('legal_data_requests').insert({
        'requesting_authority': requestingAuthority,
        'authority_contact': authorityContact,
        'legal_basis_code': legalBasisCode,
        'reference_number': referenceNumber,
        'target_user_id': targetUserId,
        'request_details': requestDetails,
      });

  Future<void> respondToLegalDataRequest(String requestId, {required String status, String? responseNotes}) =>
      _c.from('legal_data_requests').update({
        'status': status,
        'response_notes': responseNotes,
        'handled_by': SupabaseConfig.currentUserId,
        'responded_at': DateTime.now().toIso8601String(),
      }).eq('id', requestId);

  Future<List<Map<String, dynamic>>> adminVerificationRequests({String? status}) async {
    var q = _c.from('user_verification_requests').select('*, users!user_verification_requests_user_id_fkey(username)');
    final data = await (status == null ? q : q.eq('status', status)).order('submitted_at', ascending: false);
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<void> reviewVerification(String requestId, {required String status, String? notes}) =>
      _c.from('user_verification_requests').update({
        'status': status,
        'review_notes': notes,
        'reviewed_by': SupabaseConfig.currentUserId,
        'reviewed_at': DateTime.now().toIso8601String(),
      }).eq('id', requestId);
}

/// Phase 8: Admin Panel. General cross-cutting admin operations (users,
/// posts, communities, overview stats, audit log) that don't belong to any
/// single existing repository. Report/appeal/queue actions stay in
/// [ModerationRepository]; legal-specific actions stay in [LegalRepository].
class AdminRepository {
  SupabaseClient get _c => SupabaseConfig.client;

  /// Single-round-trip counts for the dashboard Overview tab.
  Future<Map<String, dynamic>> overviewStats() async {
    final data = await _c.rpc('admin_overview_stats');
    return Map<String, dynamic>.from(data as Map);
  }

  // ---- Platform analytics (Phase 15) ----

  Future<Map<String, dynamic>> platformKpis() async {
    final data = await _c.rpc('admin_platform_kpis');
    return Map<String, dynamic>.from(data as Map);
  }

  Future<List<Map<String, dynamic>>> activitySeries({int days = 30}) async {
    final data = await _c.rpc('admin_activity_series', params: {'p_days': days});
    return (data as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<List<Map<String, dynamic>>> retentionCohorts({int weeks = 8}) async {
    final data = await _c.rpc('admin_retention_cohorts', params: {'p_weeks': weeks});
    return (data as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<Map<String, dynamic>> engagementSummary({int days = 30}) async {
    final data = await _c.rpc('admin_engagement_summary', params: {'p_days': days});
    return Map<String, dynamic>.from(data as Map);
  }

  Future<Map<String, dynamic>> moderationAnalytics({int days = 30}) async {
    final data = await _c.rpc('admin_moderation_analytics', params: {'p_days': days});
    return Map<String, dynamic>.from(data as Map);
  }

  Future<List<Map<String, dynamic>>> uploadsSeries({int days = 30}) async {
    final data = await _c.rpc('admin_uploads_series', params: {'p_days': days});
    return (data as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<Map<String, dynamic>> performanceAnalytics({int days = 14}) async {
    final data = await _c.rpc('admin_performance_analytics', params: {'p_days': days});
    return Map<String, dynamic>.from(data as Map);
  }

  Future<Map<String, dynamic>> revenueReadiness({int days = 30}) async {
    final data = await _c.rpc('admin_revenue_readiness', params: {'p_days': days});
    return Map<String, dynamic>.from(data as Map);
  }

  Future<Map<String, dynamic>> crashAnalytics({int days = 14}) async {
    final data = await _c.rpc('admin_crash_analytics', params: {'p_days': days});
    return Map<String, dynamic>.from(data as Map);
  }

  // ---- Users ----

  Future<List<Map<String, dynamic>>> searchUsers({String? query, int limit = 50}) async {
    var q = _c.from('users').select('id, username, email, role, status, suspended_until, created_at, profile_photo_url');
    if (query != null && query.trim().isNotEmpty) {
      q = q.or('username.ilike.%$query%,email.ilike.%$query%');
    }
    final data = await q.order('created_at', ascending: false).limit(limit);
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<void> setUserRole(String userId, String role) async {
    await _c.rpc('set_user_role', params: {'target_user_id': userId, 'new_role': role});
    await logAction('set_user_role', targetType: 'user', targetId: userId, metadata: {'role': role});
  }

  Future<void> suspendUser(String userId, {int? durationDays, String? note}) async {
    await _c.rpc('suspend_user', params: {
      'target_user_id': userId,
      'note': note,
      'duration_days': durationDays,
    });
    await logAction('suspend_user', targetType: 'user', targetId: userId, metadata: {'duration_days': durationDays, 'note': note});
  }

  Future<void> reinstateUser(String userId) async {
    await _c.from('users').update({'status': 'active', 'suspended_until': null}).eq('id', userId);
    await logAction('reinstate_user', targetType: 'user', targetId: userId);
  }

  // ---- Posts ----

  Future<List<Map<String, dynamic>>> searchPosts({String? query, bool? removedOnly, int limit = 50}) async {
    var q = _c.from('posts').select('id, author_id, text_content, is_removed, created_at, users!posts_author_id_fkey(username)');
    if (query != null && query.trim().isNotEmpty) {
      q = q.ilike('text_content', '%$query%');
    }
    if (removedOnly == true) {
      q = q.eq('is_removed', true);
    }
    final data = await q.order('created_at', ascending: false).limit(limit);
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<void> removePost(String postId, {String? note}) async {
    await _c.rpc('soft_remove_post', params: {'post_id': postId});
    await logAction('remove_post', targetType: 'post', targetId: postId, metadata: {'note': note});
  }

  Future<void> restorePost(String postId) async {
    await _c.from('posts').update({'is_removed': false}).eq('id', postId);
    await logAction('restore_post', targetType: 'post', targetId: postId);
  }

  /// Phase 10 closeout — Item 1: full edit trail for a post, newest first.
  /// RLS (migration 031) already restricts this to the post's own author
  /// or an admin/mod, so no extra client-side gating is needed here — a
  /// non-admin caller just gets an empty/denied result.
  Future<List<Map<String, dynamic>>> editHistory(String postId) async {
    final rows = await _c.from('post_edit_history').select().eq('post_id', postId).order('edited_at', ascending: false);
    return (rows as List).cast<Map<String, dynamic>>();
  }

  /// Reverts a post's text_content to a prior post_edit_history snapshot.
  /// Server-side (migration 045) re-checks admin/mod, snapshots the
  /// pre-restore state as its own history row (tagged edit_type='restore'
  /// so the trail is never destroyed), and logs to admin_audit_log — this
  /// call is just the client-side entry point.
  Future<void> restorePostToVersion(String postId, String editHistoryId) =>
      _c.rpc('restore_post_to_version', params: {'p_post_id': postId, 'p_edit_history_id': editHistoryId});

  // ---- Communities ----

  Future<List<Map<String, dynamic>>> listCommunities({String? query, int limit = 50}) async {
    var q = _c.from('communities').select('id, name, description, created_at, member_count:community_memberships(count)');
    if (query != null && query.trim().isNotEmpty) {
      q = q.ilike('name', '%$query%');
    }
    final data = await q.order('created_at', ascending: false).limit(limit);
    return (data as List).cast<Map<String, dynamic>>();
  }

  // ---- Audit log ----

  Future<List<Map<String, dynamic>>> auditLog({int limit = 100}) async {
    final data = await _c
        .from('admin_audit_log')
        .select('*, users!admin_audit_log_admin_id_fkey(username)')
        .order('created_at', ascending: false)
        .limit(limit);
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<void> logAction(String action, {String? targetType, String? targetId, Map<String, dynamic>? metadata}) =>
      _c.rpc('log_admin_action', params: {
        'p_action': action,
        'p_target_type': targetType,
        'p_target_id': targetId,
        'p_metadata': metadata ?? {},
      });

  // ---- Security (Batch 8.2) ----

  Future<List<Map<String, dynamic>>> recentSecurityEvents({int limit = 50}) async {
    final data = await _c.from('security_events').select().order('created_at', ascending: false).limit(limit);
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<List<Map<String, dynamic>>> recentLoginFailures({int hours = 24}) async {
    final data = await _c.rpc('admin_recent_login_failures', params: {'p_hours': hours});
    return (data as List).cast<Map<String, dynamic>>();
  }

  // ---- Storage (Batch 8.2) ----

  Future<List<Map<String, dynamic>>> storageStats() async {
    final data = await _c.rpc('admin_storage_stats');
    return (data as List).cast<Map<String, dynamic>>();
  }

  // ---- Realtime Status (Batch 8.2) ----

  Future<List<Map<String, dynamic>>> realtimeTables() async {
    final data = await _c.rpc('admin_realtime_tables');
    return (data as List).cast<Map<String, dynamic>>();
  }

  /// Client-measured round trip against a trivial RPC, used as a live
  /// "is Realtime/DB actually reachable right now" check rather than a
  /// static reading.
  Future<Duration> measureRoundTrip() async {
    final sw = Stopwatch()..start();
    await _c.rpc('admin_system_health');
    sw.stop();
    return sw.elapsed;
  }

  // ---- System Health (Batch 8.2) ----

  Future<Map<String, dynamic>> systemHealth() async {
    final data = await _c.rpc('admin_system_health');
    return Map<String, dynamic>.from(data as Map);
  }

  // ---- Backup Status (Batch 8.2) ----

  Future<List<Map<String, dynamic>>> backupLog({int limit = 30}) async {
    final data = await _c.from('backup_log').select().order('run_at', ascending: false).limit(limit);
    return (data as List).cast<Map<String, dynamic>>();
  }

  // ---- Moderator Management / Role Management (Batch 8.3) ----

  static const permissionCatalog = [
    'manage_users',
    'manage_posts',
    'manage_communities',
    'manage_reports',
    'manage_media',
    'manage_legal',
    'manage_announcements',
    'view_analytics',
    'view_security',
  ];

  Future<List<Map<String, dynamic>>> moderatorActivity() async {
    final data = await _c.rpc('admin_moderator_activity');
    return (data as List).cast<Map<String, dynamic>>();
  }

  // ---- Permissions (Batch 8.3) ----

  Future<Set<String>> permissionsFor(String userId) async {
    final data = await _c.from('moderator_permissions').select('permission_key').eq('user_id', userId);
    return (data as List).map((r) => r['permission_key'].toString()).toSet();
  }

  Future<void> grantPermission(String userId, String key) =>
      _c.rpc('grant_moderator_permission', params: {'target_user_id': userId, 'p_key': key});

  Future<void> revokePermission(String userId, String key) =>
      _c.rpc('revoke_moderator_permission', params: {'target_user_id': userId, 'p_key': key});

  // ---- Announcements (Batch 8.4) ----

  Future<List<Map<String, dynamic>>> announcements() async {
    final data = await _c.from('announcements').select().order('created_at', ascending: false);
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<void> createAnnouncement({required String title, required String body, String severity = 'info', DateTime? expiresAt}) async {
    await _c.from('announcements').insert({
      'title': title,
      'body': body,
      'severity': severity,
      'created_by': SupabaseConfig.currentUserId,
      'expires_at': expiresAt?.toIso8601String(),
    });
    await logAction('create_announcement', targetType: 'announcement', metadata: {'title': title});
  }

  Future<void> setAnnouncementActive(String id, bool active) async {
    await _c.from('announcements').update({'is_active': active}).eq('id', id);
    await logAction(active ? 'activate_announcement' : 'deactivate_announcement', targetType: 'announcement', targetId: id);
  }

  Future<void> deleteAnnouncement(String id) async {
    await _c.from('announcements').delete().eq('id', id);
    await logAction('delete_announcement', targetType: 'announcement', targetId: id);
  }

  // ---- Notifications (Batch 8.4) ----

  /// Aggregate-only stats (never individual notification rows — see
  /// migration 030 for why: recipient/actor data is private activity
  /// data and stays self-read-only).
  Future<Map<String, dynamic>> notificationStats() async {
    final data = await _c.rpc('admin_notification_stats');
    return Map<String, dynamic>.from(data as Map);
  }

  /// Phase 9. Fans an `admin_broadcast` notification out to everyone
  /// matching [audience] (`all` | `moderators` | `admins`). Returns the
  /// number of recipients.
  Future<int> sendAdminBroadcast({required String title, required String body, String audience = 'all'}) async {
    final count = await _c.rpc('admin_send_broadcast', params: {'p_title': title, 'p_body': body, 'p_audience': audience});
    return count as int;
  }

  Future<List<Map<String, dynamic>>> recentBroadcasts() async {
    final data = await _c.from('admin_broadcasts').select().order('created_at', ascending: false).limit(20);
    return (data as List).cast<Map<String, dynamic>>();
  }

  // ---- Settings (Batch 8.4) ----

  Future<List<Map<String, dynamic>>> appConfig() async {
    final data = await _c.from('app_config').select().order('key');
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<void> setConfigValue(String key, dynamic value) async {
    await _c.from('app_config').upsert({'key': key, 'value': value, 'updated_at': DateTime.now().toIso8601String()});
    await logAction('set_config', targetType: 'app_config', targetId: key, metadata: {'value': value});
  }
}
