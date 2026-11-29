import Foundation

/// The local MCP's guides, read with `read_guide`: what an agent needs to
/// use a group of tools well, loaded only when it is about to. The
/// instructions stay a short router and the tool descriptions one or two
/// sentences, as on Masko's cloud MCP.
enum MaskoMCPGuides {
    static let topics: [String: String] = [
        "show": show, "talk": talk, "mascots": mascots, "visits": visits,
    ]

    static let show = """
    Showing things on screen

    1. Find the thing by its visible text: find_on_screen with text and app (default: the front app). Labels are in the app's language. When nothing matches, the answer lists the buttons and links on screen: pick the one that means what you want and use its exact text.
    2. Play an animation on it: play with animation, app and element (or x and y, in screenshot points). The mascot walks over and fits the animation onto it with its motion analysis: a pointing animation puts the hand's touch on it, a jump's landing puts the feet on it. part (such as right_hand, left_foot or a prop) and at (touch, landing, takeoff, turn, appears, disappears) choose another part or moment. An animation without moments stands beside the target.
    3. get_status lists the mascot's animations under moves.animations: actions such as pointRight and moods such as celebrate or working. Use a pointing one for buttons and rows; near a screen edge the mirrored one is used.

    - move_to only walks there. say on play adds a short line.
    - Never click or type for the person: show them, they act.
    - One or two moves in a turn, only when they help.
    - Out of reach: just above the Dock and under the menu bar.
    - debug_motion draws the motion boxes and the last fit, to check precision.
    """

    static let talk = """
    Talking to the person

    - say: one short line in a bubble next to the mascot, for news the person may miss while away from the terminal: a long task finished, tests pass or fail, something needs them. Plain words, under 15 words, no code.
    - ask: a question card that waits for the answer. Use it when you need a decision and the person may not be watching the terminal. Give 2 to 4 short options when you can. It returns the choice, or "no answer" after timeout_seconds: then carry on without it or ask in the terminal.
    - Not for every step: the mascot already reacts to your work on its own.
    - When the mascot is hidden, say and ask cannot reach the person; use the terminal.
    """

    static let mascots = """
    Mascots and agents on this Mac

    - list_mascots: the installed mascots and which one is on the desk. use_mascot puts one on the desk, remove_mascot removes one. show_mascot and hide_mascot.
    - add_mascot installs a released mascot from its link and puts it on the desk; adding it again updates it. Links: the masko_agent_link Masko's cloud MCP returns for this Mac (its one-time code links this Mac to the account), a public link …/v1/public/canvases/{id}/delivery, a private app link …/v1/canvases/{id}/delivery?key=masko_app_…, or a public canvas id.
    - New mascots and new animations are not made here: make them with Masko's cloud MCP at https://mcp.masko.ai (create_mascot, create_canvas, generate_canvas, release_canvas), then add_mascot the release.
    - list_agents, connect_agent, disconnect_agent: which coding agents the mascot reacts to (claude-code, codex, cursor, kimi-code, grok-build, opencode, hermes).
    - get_diagnostics when the mascot does not react to an agent.
    """

    static let visits = """
    Visits from other people's mascots

    - visit: another mascot walks onto this screen with a message (and a talking clip when given), waits for OK or a typed reply, and walks out. Returns the reply.
    - Between Macs: set_address chooses this Mac's address (like @sam). add_contact asks someone to accept visits; they accept or block on their screen. send_visit sends the mascot on the desk with a message; it waits in their mailbox while their Mac is off, and their answer comes back as a visit.
    - Nobody can visit before being accepted. Up to 20 visits a day to one person.
    """
}
