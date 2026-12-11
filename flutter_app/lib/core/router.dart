import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../features/admin/admin_dashboard_screen.dart';
import '../features/admin/admin_moderation_screen.dart';
import '../features/auth/forgot_password_screen.dart';
import '../features/auth/login_screen.dart';
import '../features/auth/reset_password_screen.dart';
import '../features/auth/signup_screen.dart';
import '../features/auth/verify_email_screen.dart';
import '../features/auth/verify_phone_screen.dart';
import '../features/beta/beta_gate.dart';
import '../features/bookmarks/bookmarks_screen.dart';
import '../features/communities/communities_screen.dart';
import '../features/communities/community_chat_screen.dart';
import '../features/communities/community_analytics_screen.dart';
import '../features/communities/community_detail_screen.dart';
import '../features/communities/community_events_screen.dart';
import '../features/communities/community_members_screen.dart';
import '../features/communities/create_community_screen.dart';
import '../features/pages/create_page_screen.dart';
import '../features/pages/followed_pages_screen.dart';
import '../features/pages/my_pages_screen.dart';
import '../features/pages/page_analytics_screen.dart';
import '../features/pages/page_chat_screen.dart';
import '../features/pages/page_content_screen.dart';
import '../features/pages/page_discovery_screen.dart';
import '../features/pages/page_followers_screen.dart';
import '../features/messages/dm_chat_screen.dart';
import '../features/messages/dm_inbox_screen.dart';
import '../features/pages/page_inbox_screen.dart';
import '../features/pages/page_manage_screen.dart';
import '../features/pages/page_marketplace_screen.dart';
import '../features/pages/page_messaging_settings_screen.dart';
import '../features/pages/page_preview_screen.dart';
import '../features/pages/page_profile_screen.dart';
import '../features/pages/page_reviews_screen.dart';
import '../features/pages/page_settings_screen.dart';
import '../features/pages/page_subscriptions_screen.dart';
import '../features/pages/page_team_screen.dart';
import '../features/communities/edit_community_screen.dart';
import '../features/home/home_feed_screen.dart';
import '../features/home/post_detail_screen.dart';
import '../features/home/post_replies_screen.dart';
import '../features/legal/admin_legal_dashboard_screen.dart';
import '../features/legal/admin_copyright_screen.dart';
import '../features/legal/file_complaint_screen.dart';
import '../features/legal/file_copyright_notice_screen.dart';
import '../features/legal/my_copyright_screen.dart';
import '../features/legal/my_legal_screen.dart';
import '../features/media/media_viewer_screen.dart';
import '../features/moderation/my_moderation_screen.dart';
import '../features/notifications/notifications_screen.dart';
import '../features/posts/create_post_screen.dart';
import '../features/posts/edit_post_screen.dart';
import '../features/posts/scheduled_posts_screen.dart';
import '../features/profile/edit_profile_screen.dart';
import '../features/profile/profile_screen.dart';
import '../features/profile/user_profile_screen.dart';
import '../features/profile/monetization_settings_screen.dart';
import '../features/profile/accessibility_settings_screen.dart';
import '../features/profile/settings_screen.dart';
import 'l10n/app_l10n.dart';
import '../features/profile/close_friends_screen.dart';
import '../features/privacy/data_privacy_screen.dart';
import '../features/privacy/mute_list_screen.dart';
import 'responsive.dart';
import '../features/reports/report_screen.dart';
import '../features/search/search_screen.dart';
import 'supabase_client.dart';
import '../features/auth/mfa_challenge_screen.dart';
import '../features/profile/security_screen.dart';
import '../features/profile/change_username_screen.dart';
import '../features/profile/request_verification_screen.dart';
import '../shared/services/mfa_service.dart';

final rootScaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

final appRouter = GoRouter(
  refreshListenable: MfaGate.pending,
  errorBuilder: (context, state) {
    final text = state.error?.toString() ?? '';
    final isAuthLinkError = text.contains('otp_expired') ||
        text.contains('access_denied') ||
        text.contains('invalid_request');
    return Scaffold(
      appBar: AppBar(title: const Text('NollyJolly')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                isAuthLinkError
                    ? 'This link has expired or was already used.'
                    : "That page doesn't exist.",
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 20),
              if (isAuthLinkError)
                FilledButton(
                  onPressed: () => context.go('/forgot'),
                  child: const Text('Request a new link'),
                )
              else
                FilledButton(
                  onPressed: () => context.go('/'),
                  child: const Text('Go home'),
                ),
            ],
          ),
        ),
      ),
    );
  },
  redirect: (context, state) {
    final authed = SupabaseConfig.maybeClient?.auth.currentUser != null;
    final path = state.uri.path;
    final onAuth = _authRoutes.contains(path);
    final protected = _protectedRoutes.contains(path);

    // 2FA: a signed-in AAL1 session with a verified factor on an untrusted
    // device may only see the challenge screen.
    if (authed && MfaGate.pending.value) {
      return path == '/mfa-challenge' ? null : '/mfa-challenge';
    }
    if (path == '/mfa-challenge') {
      return authed ? '/' : '/login';
    }

    if (!authed && protected) {
      return _loginLocation(redirect: state.uri.toString());
    }

    if (authed && onAuth) {
      return _safeRedirect(state.uri.queryParameters['redirect']) ?? '/';
    }

    return null;
  },
  routes: [
    ShellRoute(
      builder: (_, state, child) => MainNav(location: state.uri.path, child: child),
      routes: [
        GoRoute(path: '/', builder: (_, __) => const HomeFeedScreen()),
        GoRoute(path: '/communities', builder: (_, __) => const CommunitiesScreen()),
        GoRoute(
          path: '/create-post',
          builder: (_, s) => CreatePostScreen(
            communityId: s.uri.queryParameters['communityId'],
            quotePostId: s.uri.queryParameters['quotePostId'],
            sharedText: s.uri.queryParameters['sharedText'],
          ),
        ),
        GoRoute(path: '/search', builder: (_, s) => SearchScreen(initialQuery: s.uri.queryParameters['q'])),
        GoRoute(path: '/edit-post', builder: (_, s) => EditPostScreen(postId: s.uri.queryParameters['postId']!)),
        GoRoute(path: '/profile', builder: (_, __) => const ProfileScreen()),
      ],
    ),
    GoRoute(path: '/login', builder: (_, s) => LoginScreen(redirect: s.uri.queryParameters['redirect'])),
    GoRoute(path: '/signup', builder: (_, s) => SignupScreen(redirect: s.uri.queryParameters['redirect'])),
    GoRoute(path: '/register', builder: (_, s) => SignupScreen(redirect: s.uri.queryParameters['redirect'])),
    GoRoute(path: '/forgot', builder: (_, __) => ForgotPasswordScreen()),
    GoRoute(path: '/mfa-challenge', builder: (_, __) => const MfaChallengeScreen()),
    GoRoute(path: '/security', builder: (_, __) => const SecurityScreen()),
    GoRoute(path: '/change-username', builder: (_, __) => const ChangeUsernameScreen()),
    GoRoute(path: '/request-verification', builder: (_, __) => const RequestVerificationScreen()),
    GoRoute(path: '/reset-password', builder: (_, __) => const ResetPasswordScreen()),
    GoRoute(path: '/verify-phone', builder: (_, s) => VerifyPhoneScreen(phone: s.uri.queryParameters['phone'] ?? '')),
    GoRoute(
      path: '/verify-email',
      builder: (_, s) => VerifyEmailScreen(
        email: s.uri.queryParameters['email'] ?? '',
        phone: s.uri.queryParameters['phone'],
      ),
    ),
    GoRoute(path: '/community', builder: (_, s) => CommunityDetailScreen(communityId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/create-community', builder: (_, __) => const CreateCommunityScreen()),
    GoRoute(path: '/my-pages', builder: (_, __) => const MyPagesScreen()),
    GoRoute(path: '/create-page', builder: (_, __) => const CreatePageScreen()),
    GoRoute(path: '/discover-pages', builder: (_, __) => const PageDiscoveryScreen()),
    GoRoute(path: '/page-preview', builder: (_, s) => PagePreviewScreen(pageId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/page-profile', builder: (_, s) => PageProfileScreen(pageId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/page-manage', builder: (_, s) => PageManageScreen(pageId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/page-settings', builder: (_, s) => PageSettingsScreen(pageId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/page-content', builder: (_, s) => PageContentScreen(pageId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/page-team', builder: (_, s) => PageTeamScreen(pageId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/page-followers', builder: (_, s) => PageFollowersScreen(pageId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/page-reviews', builder: (_, s) => PageReviewsScreen(pageId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(
      path: '/page-subscriptions',
      builder: (_, s) => PageSubscriptionsScreen(pageId: s.uri.queryParameters['id'] ?? '', pageName: s.uri.queryParameters['name']),
    ),
    GoRoute(
      path: '/page-marketplace',
      builder: (_, s) => PageMarketplaceScreen(pageId: s.uri.queryParameters['id'] ?? '', pageName: s.uri.queryParameters['name']),
    ),
    GoRoute(
      path: '/page-analytics',
      builder: (_, s) => PageAnalyticsScreen(pageId: s.uri.queryParameters['id'] ?? '', pageName: s.uri.queryParameters['name']),
    ),
    GoRoute(path: '/followed-pages', builder: (_, __) => const FollowedPagesScreen()),
    GoRoute(path: '/messages', builder: (_, __) => const DmInboxScreen()),
    GoRoute(
      path: '/dm-chat',
      builder: (_, s) => DmChatScreen(
        conversationId: s.uri.queryParameters['id'] ?? '',
        otherUserId: s.uri.queryParameters['user'] ?? '',
        otherUsername: s.uri.queryParameters['name'],
      ),
    ),
    GoRoute(path: '/page-inbox', builder: (_, s) => PageInboxScreen(pageId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/page-chat', builder: (_, s) => PageChatScreen(pageId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/page-messaging-settings', builder: (_, s) => PageMessagingSettingsScreen(pageId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/community-members', builder: (_, s) => CommunityMembersScreen(communityId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(
      path: '/community-chat',
      builder: (_, s) => CommunityChatScreen(
        communityId: s.uri.queryParameters['id'] ?? '',
        communityName: s.uri.queryParameters['name'],
      ),
    ),
    GoRoute(
      path: '/community-analytics',
      builder: (_, s) => CommunityAnalyticsScreen(
        communityId: s.uri.queryParameters['id'] ?? '',
        communityName: s.uri.queryParameters['name'],
      ),
    ),
    GoRoute(
      path: '/community-events',
      builder: (_, s) => CommunityEventsScreen(
        communityId: s.uri.queryParameters['id'] ?? '',
        communityName: s.uri.queryParameters['name'],
      ),
    ),
    GoRoute(path: '/edit-community', builder: (_, s) => EditCommunityScreen(communityId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/notifications', builder: (_, __) => const NotificationsScreen()),
    GoRoute(path: '/user', builder: (_, s) => UserProfileScreen(userId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/bookmarks', builder: (_, __) => const BookmarksScreen()),
    GoRoute(path: '/edit-profile', builder: (_, __) => const EditProfileScreen()),
    GoRoute(path: '/monetization', builder: (_, __) => const MonetizationSettingsScreen()),
    GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
    GoRoute(path: '/settings/accessibility', builder: (_, __) => const AccessibilitySettingsScreen()),
    GoRoute(path: '/scheduled-posts', builder: (_, __) => const ScheduledPostsScreen()),
    GoRoute(path: '/close-friends', builder: (_, __) => const CloseFriendsScreen()),
    GoRoute(path: '/post', builder: (_, s) => PostDetailScreen(postId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(path: '/post/replies', builder: (_, s) => PostRepliesScreen(postId: s.uri.queryParameters['id'] ?? '')),
    GoRoute(
      path: '/media',
      builder: (_, s) => MediaViewerScreen(
        url: s.uri.queryParameters['url'] ?? '',
        isVideo: s.uri.queryParameters['type'] == 'video',
      ),
    ),
    GoRoute(
      path: '/report',
      builder: (_, s) => ReportScreen(
        postId: s.uri.queryParameters['postId'],
        userId: s.uri.queryParameters['userId'],
      ),
    ),
    GoRoute(path: '/admin', builder: (_, __) => const AdminDashboardScreen()),
    GoRoute(path: '/admin/moderation', builder: (_, __) => const AdminModerationScreen()),
    GoRoute(path: '/my-moderation', builder: (_, __) => const MyModerationScreen()),
    GoRoute(path: '/data-privacy', builder: (_, __) => const DataPrivacyScreen()),
    GoRoute(path: '/muted-accounts', builder: (_, __) => const MuteListScreen()),
    GoRoute(
      path: '/file-complaint',
      builder: (_, s) => FileComplaintScreen(
        postId: s.uri.queryParameters['postId'],
        userId: s.uri.queryParameters['userId'],
      ),
    ),
    GoRoute(path: '/my-legal', builder: (_, __) => const MyLegalScreen()),
    GoRoute(path: '/admin/legal', builder: (_, __) => const AdminLegalDashboardScreen()),
    GoRoute(path: '/copyright', builder: (_, __) => const MyCopyrightScreen()),
    GoRoute(
      path: '/copyright/new',
      builder: (_, s) => FileCopyrightNoticeScreen(postId: s.uri.queryParameters['postId']),
    ),
    GoRoute(path: '/admin/copyright', builder: (_, __) => const AdminCopyrightScreen()),
  ],
);

class MainNav extends StatelessWidget {
  const MainNav({super.key, required this.child, required this.location});
  final Widget child;
  final String location;

  static const _tabs = ['/', '/communities', '/create-post', '/search', '/profile'];
  static const _icons = [
    Icons.home_outlined,
    Icons.groups_outlined,
    Icons.add_box_outlined,
    Icons.search,
    Icons.person_outline,
  ];

  int _indexFor(String location) {
    if (location.startsWith('/communities')) return 1;
    if (location.startsWith('/create-post')) return 2;
    if (location.startsWith('/search')) return 3;
    if (location.startsWith('/profile')) return 4;
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final index = _indexFor(location);
    final l = AppL10n.of(context);
    final labels = [l.navHome, l.navCommunities, l.navCreatePost, l.navSearch, l.navProfile];

    if (Breakpoints.isDesktop(context)) {
      return Scaffold(
        body: Row(
          children: [
            NavigationRail(
              selectedIndex: index,
              onDestinationSelected: (i) => context.go(_tabs[i]),
              labelType: NavigationRailLabelType.all,
              destinations: [
                for (int i = 0; i < labels.length; i++)
                  NavigationRailDestination(icon: Icon(_icons[i]), label: Text(labels[i])),
              ],
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: BetaGate(
                child: ResponsiveCenter(child: child),
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      body: BetaGate(
        child: Breakpoints.isTablet(context) ? ResponsiveCenter(child: child) : child,
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: index,
        onTap: (i) => context.go(_tabs[i]),
        type: BottomNavigationBarType.fixed,
        items: [
          for (int i = 0; i < labels.length; i++)
            BottomNavigationBarItem(icon: Icon(_icons[i]), label: labels[i], tooltip: labels[i]),
        ],
      ),
    );
  }
}

const _authRoutes = {
  '/login',
  '/signup',
  '/register',
  '/forgot',
  '/verify-phone',
  '/verify-email',
};

const _protectedRoutes = {
  '/create-post',
  '/edit-post',
  '/profile',
  '/edit-profile',
  '/settings',
  '/security',
  '/change-username',
  '/request-verification',
  '/bookmarks',
  '/notifications',
  '/my-pages',
  '/create-page',
  '/discover-pages',
  '/followed-pages',
  '/page-manage',
  '/page-settings',
  '/page-content',
  '/page-team',
  '/page-followers',
  '/page-reviews',
  '/page-subscriptions',
  '/page-marketplace',
  '/page-analytics',
  '/messages',
  '/dm-chat',
  '/page-inbox',
  '/page-chat',
  '/page-messaging-settings',
  '/scheduled-posts',
  '/close-friends',
  '/monetization',
  '/admin',
  '/admin/moderation',
  '/my-moderation',
  '/data-privacy',
  '/muted-accounts',
  '/file-complaint',
  '/my-legal',
  '/admin/legal',
  '/copyright',
  '/copyright/new',
  '/admin/copyright',
};

String _loginLocation({required String redirect}) => '/login?redirect=${Uri.encodeComponent(redirect)}';

String? _safeRedirect(String? redirect) {
  if (redirect == null || redirect.isEmpty) return null;
  final uri = Uri.tryParse(redirect);
  if (uri == null || !uri.isAbsolute && !uri.path.startsWith('/')) return null;
  if (uri.hasScheme || uri.host.isNotEmpty) return null;
  return redirect;
}