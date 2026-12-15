// Settings fixed when the app is built: edit these and rebuild. Everything else can be changed in the app (Settings.swift).

enum Tuning {
    static let startDistance = 22.0   // where the camera starts on the command line, M (in the app: Flight.opening)
    static let startTilt = 0.2        // its height above the disc's plane there, radians
    static let cruiseSpeed = 0.5, sprintSpeed = 0.9   // top speeds (the second with Shift), as fractions of the speed of light
    static let easeTime = 0.35        // seconds to get up to speed, or stop
    static let farthest = 70.0        // furthest you can fly, M
    static let fallRate = 4.0         // free fall: proper time, M per second at r = 6 M

    // ray steps: × distance to the horizon, and the longest near the disc. Checked against steps 7× finer: 0.1/255 mean error
    static let stepPerDistance = 0.3, longestStep = 3.0

    static let plungeOpacity = 0.6    // the gas plunging inside the innermost stable orbit: its optical depth, next to the disc's (at most 1)
    static let escapeRadius = 240.0   // where rays count as escaped and farField takes over (in this chart it needs 240 M for a third of a pixel)
}
