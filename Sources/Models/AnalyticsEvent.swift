import Foundation

/// Typed event names sent to PostHog. The raw string is the event name as it
/// appears in PostHog. All desktop events are prefixed `desktop_` so they can
/// be filtered apart from the web app events that share the same project.
enum AnalyticsEvent: String {
    // Lifecycle
    case appLaunched          = "desktop_app_launched"
    case appBackgrounded      = "desktop_app_backgrounded"
    /// `app_will_terminate` (with source) in the action property. Named
    /// after the old main window, which also sent its closes here.
    case dashboardWindowEvent = "desktop_dashboard_window_event"
    case usageHeartbeat       = "desktop_usage_heartbeat"
    case uncleanPreviousExit  = "desktop_unclean_previous_exit"
    case postHogCrashTestRequested = "desktop_posthog_crash_test_requested"
    /// Once per active calendar day - trustworthy DAU/WAU/retention for a
    /// resident menu-bar app that otherwise only signals on cold launch.
    case dailyActive          = "desktop_daily_active"
    /// Once per UTC day when Masko performs meaningful product work, such as
    /// receiving an agent event or presenting a permission request.
    case dailyProductActive   = "desktop_daily_product_active"
    /// Once per UTC day when the person directly interacts with Masko.
    case dailyHumanActive     = "desktop_daily_human_active"
    /// Throttled pulse that a real agent hook reached the app (the product's
    /// live heartbeat - "connected AND firing", not just installed).
    case agentEvent           = "desktop_agent_event"

    // Hook + integration
    case hookReinstallAttempted = "desktop_hook_reinstall_attempted"
    case ideExtensionStatusRefreshed = "desktop_ide_extension_status_refreshed"
    case operationalError     = "desktop_operational_error"

    // Navigation
    /// A control brought an agent's terminal to the front:
    /// surface, target, result and agent.
    case jumpedToAgent        = "desktop_jumped_to_agent"
    case notificationOpened   = "desktop_notification_opened"
    case notificationActionClicked = "desktop_notification_action_clicked"
    case radialMenuOpened     = "desktop_radial_menu_opened"
    case radialMenuActionSelected = "desktop_radial_menu_action_selected"
    case radialMenuDismissed  = "desktop_radial_menu_dismissed"
    case overlayContextMenuOpened = "desktop_overlay_context_menu_opened"
    case overlayContextActionClicked = "desktop_overlay_context_action_clicked"
    case sessionSwitcherConfirmed = "desktop_session_switcher_confirmed"
    case appLifecycleChanged  = "desktop_app_lifecycle_changed"

    // Account and mascot library
    case mascotRemoved             = "desktop_mascot_removed"
    case signedIn                  = "desktop_signed_in"
    case mascotAddedFromLink       = "desktop_mascot_added_from_link"
    /// The mascot talked about the latest update (`WhatsNewTalk`):
    /// `outcome` is `finished` or `never_started`.
    case whatsNewPlayed            = "desktop_whats_new_played"
    /// A person came from Masko for Mac, at first launch: `mascots` copied,
    /// `clips_present`, `clips_missing`, `own_mascot_on_desk`, `switched`
    /// (its last version handed over), `agents_reconnected`,
    /// `sessions_carried` (open sessions that stayed listed).
    case macLibraryCopied          = "desktop_mac_library_copied"
    /// Claude accounts of a person who came from Masko for Mac were taken
    /// over, once per way of finding them: `accounts` is how many, `found`
    /// is `settings` (registered in Masko for Mac) or `leftover_hooks` (a
    /// folder that still held its hooks).
    case claudeAccountsCarried     = "desktop_claude_accounts_carried"

    // First-launch tour (FirstLaunchTour)
    /// The tour began; `sound_prompt` says whether the Mac was silent first.
    case tourStarted               = "desktop_tour_started"
    /// One clip of the tour started: `clip`, `step`, `seconds`.
    case tourStep                  = "desktop_tour_step"
    /// The Mac was muted or silent before the tour: `muted_in_app`, `sound_on_after`.
    case tourSoundPrompt           = "desktop_tour_sound_prompt"
    /// What the person did when the tour waited on Connect:
    /// `answer` connected, not_connected or no_answer.
    case tourConnectAnswered       = "desktop_tour_connect_answered"
    /// The tour reached its end: `steps`, `seconds`.
    case tourFinished              = "desktop_tour_finished"
    /// Skipped from the menu bar: `last_clip`, `steps`, `seconds`.
    case tourSkipped               = "desktop_tour_skipped"
    /// The tour could not start (the mascot never played its first clip).
    case tourNotStarted            = "desktop_tour_not_started"
    /// The end card: `action` masko, github, close (Done or the cross) or timed_out.
    case tourCardAction            = "desktop_tour_card_action"
    /// A link in the menu bar menu: `link` own_mascot, github, skip_tour or replay_tour.
    case menuBarLinkClicked        = "desktop_menu_bar_link_clicked"

    // Mascot usage
    case mascotActivated      = "desktop_mascot_activated"
    case mascotInstalled      = "desktop_mascot_installed"
    case mascotChanged        = "desktop_mascot_changed"
    case mascotInteractionRollup = "desktop_mascot_interaction_rollup"
    /// Windowed rollup of time where the mascot overlay is active with a
    /// known mascot. This is the source of truth for visible mascot duration.
    case mascotVisibleRollup  = "desktop_mascot_visible_rollup"
    /// Windowed rollup of behaviors requested of the mascot, by source
    /// (which agent / app / environment) and family. The demand side.
    case mascotRequested      = "desktop_mascot_requested"
    /// A request whose performance did not play as asked: `fallback` (another
    /// request played) or `unsupported` (nothing could) in delivery_outcome,
    /// once per request and outcome. A delivered performance sends nothing.
    case mascotPerformanceResolved = "desktop_mascot_performance_resolved"
    /// A resolved performance whose graph media could not become displayable.
    case mascotPlaybackFailed = "desktop_mascot_playback_failed"
    /// Windowed rollup of animations the mascot actually played, per mascot,
    /// with per-loop and per-transition counts. The played side. The gap
    /// between requested and reacted is the "broken for this user" signal.
    case mascotReacted        = "desktop_mascot_reacted"
    /// Windowed rollup of animations that should have played but did not
    /// (missing video, or a stalled transition that snapped). Health signal.
    case mascotAnimationFailed = "desktop_mascot_animation_failed"

    // Permission flow
    case permissionShown      = "desktop_permission_shown"
    case permissionApproved   = "desktop_permission_approved"
    case permissionDenied     = "desktop_permission_denied"
    case permissionTimeout    = "desktop_permission_timeout"
    /// A request that left without an answer: dismissed, removed or
    /// native_prompt in the reason property.
    case permissionDismissed  = "desktop_permission_dismissed"

    // Sparkle
    case updateAvailable      = "desktop_update_available"
    case updateInstalled      = "desktop_update_installed"
    case updateBannerClicked  = "desktop_update_banner_clicked"
    case updateInstallStarted = "desktop_update_install_started"

    // Pause, Resume, Hide and Show: paused, resumed, hidden or shown in the
    // action property, with source; hidden and shown carry was_snoozed.
    case mascotPauseChanged   = "desktop_mascot_pause_changed"
    /// The menu bar's Mute: `muted`.
    case soundMuteChanged     = "desktop_sound_mute_changed"
    /// The menu bar's Open at login: `enabled` (what macOS reports after
    /// the change) and `requested`.
    case loginItemChanged     = "desktop_login_item_changed"
}
