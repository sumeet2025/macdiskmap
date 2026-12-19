import Foundation

/// The built-in rules. Kept as plain data so they're easy to read, review and extend.
public enum SafetyRuleBook {
    public static let standard: [SafetyRule] = [
        // MARK: macOS itself
        SafetyRule("/", .exact, .protected, "The top of your startup disk. Everything on the Mac lives here.", locked: true),
        SafetyRule("/System", .tree, .protected, "Part of macOS. Deleting anything here can stop your Mac from starting.", locked: true),
        SafetyRule("/usr", .tree, .protected, "Programs macOS needs to run. Leave these alone.", locked: true),
        SafetyRule("/bin", .tree, .protected, "Programs macOS needs to run. Leave these alone.", locked: true),
        SafetyRule("/sbin", .tree, .protected, "Programs macOS needs to run. Leave these alone.", locked: true),
        SafetyRule("/private", .tree, .protected, "System files macOS manages itself, such as swap and the sleep image.", locked: true),
        SafetyRule("/cores", .tree, .checkFirst, "Crash dumps from programs. Usually safe to delete if you're not debugging a crash."),
        SafetyRule("/Library", .tree, .checkFirst, "Shared settings and support files for apps and drivers on this Mac. Some apps stop working without them."),
        SafetyRule("/Library/Caches", .tree, .safe, "Shared caches. Apps rebuild them when needed."),
        SafetyRule("/Library/Logs", .tree, .safe, "Old log files. Only useful when troubleshooting."),
        SafetyRule("/Applications", .exact, .protected, "The Applications folder itself. Delete individual apps instead."),
        SafetyRule("/Applications", .tree, .checkFirst, "An app. Deleting it removes the app; its settings and data stay in your Library."),
        SafetyRule("/Users", .exact, .protected, "Holds every account's home folder."),
        SafetyRule("/Volumes", .exact, .protected, "Where other drives appear. Not a real folder to clean."),
        SafetyRule("/Volumes/*", .exact, .protected, "The top of a drive. Delete things inside it instead."),
        SafetyRule("Backups.backupdb", .name, .protected, "Time Machine backups. Remove old backups from Time Machine, not here."),
        SafetyRule("*.backupbundle", .name, .protected, "Time Machine backups. Remove old backups from Time Machine, not here."),

        // MARK: Your home folder
        SafetyRule("~", .exact, .protected, "Your home folder, with all your files and settings."),
        SafetyRule("~/Applications", .tree, .checkFirst, "An app. Deleting it removes the app; its settings and data stay in your Library."),
        SafetyRule("~/Documents", .tree, .checkFirst, "Your own files. Only you know if you still need them."),
        SafetyRule("~/Desktop", .tree, .checkFirst, "Your own files. Only you know if you still need them."),
        SafetyRule("~/Pictures", .tree, .checkFirst, "Your pictures. Make sure they're backed up or no longer needed."),
        SafetyRule("~/Movies", .tree, .checkFirst, "Your videos. Make sure they're backed up or no longer needed."),
        SafetyRule("~/Music", .tree, .checkFirst, "Your music. Make sure it's backed up or no longer needed."),
        SafetyRule("~/Downloads", .tree, .checkFirst, "Things you downloaded. Often fine to clear, but look for anything you still need."),
        SafetyRule("~/.Trash", .tree, .safe, "Already in the Trash."),
        SafetyRule("~/.MacDiskMapVault", .tree, .checkFirst, "Things you deleted with MacDiskMap. Use the Vault screen to put them back or empty it."),
        SafetyRule(".MacDiskMapVault", .name, .checkFirst, "Things you deleted with MacDiskMap. Use the Vault screen to put them back or empty it."),
        SafetyRule("*.photoslibrary", .name, .protected, "Your Photos library. Delete photos inside the Photos app so the library stays intact."),
        SafetyRule("*.musiclibrary", .name, .protected, "Your Music library. Remove songs inside the Music app."),
        SafetyRule("*.tvlibrary", .name, .protected, "Your TV library. Remove videos inside the TV app."),

        // MARK: ~/Library
        SafetyRule("~/Library", .tree, .checkFirst, "Settings and data for your apps. Some folders in here are safe to clear, many aren't."),
        SafetyRule("~/Library/Caches", .tree, .safe, "App caches. Apps rebuild them when needed; they may be a little slower the first time."),
        SafetyRule("~/Library/Logs", .tree, .safe, "Old log files. Only useful when troubleshooting."),
        SafetyRule("~/Library/Keychains", .tree, .protected, "Your saved passwords, keys and certificates."),
        SafetyRule("~/Library/Preferences", .tree, .protected, "Your app settings. Deleting them resets apps."),
        SafetyRule("~/Library/Mail", .tree, .protected, "Your email stored on this Mac. Delete messages in Mail instead."),
        SafetyRule("~/Library/Messages", .tree, .protected, "Your Messages history and attachments. Delete conversations in Messages instead."),
        SafetyRule("~/Library/Mobile Documents", .tree, .protected, "Your iCloud Drive. Deleting here deletes from iCloud on all your devices."),
        SafetyRule("~/Library/CloudStorage", .tree, .protected, "Files synced with cloud services such as Dropbox or Google Drive. Deleting here deletes them from the cloud too."),
        SafetyRule("~/Library/Group Containers", .tree, .checkFirst, "Data shared between apps from the same developer, such as Office or Messages."),
        SafetyRule("~/Library/Containers", .tree, .checkFirst, "Each sandboxed app's data. Deleting one resets that app."),
        SafetyRule("~/Library/Application Support", .tree, .checkFirst, "Data your apps keep, such as libraries, saves and databases."),
        SafetyRule("~/Library/Application Support/MobileSync/Backup", .tree, .checkFirst, "iPhone and iPad backups. Keep at least the newest backup of each device."),
        SafetyRule("~/Library/Developer/Xcode/DerivedData", .tree, .safe, "Xcode build files. Xcode rebuilds them."),
        SafetyRule("~/Library/Developer/Xcode/iOS DeviceSupport", .tree, .safe, "Debug symbols for devices. Xcode copies them again when you connect a device."),
        SafetyRule("~/Library/Developer/Xcode/Archives", .tree, .checkFirst, "Builds you archived for release. You need them to read crash reports for those versions."),
        SafetyRule("~/Library/Developer/CoreSimulator/Caches", .tree, .safe, "Simulator caches. Rebuilt when needed."),
        SafetyRule("~/Library/Developer/CoreSimulator/Devices", .tree, .checkFirst, "Simulators and the apps and data in them. Remove old ones in Xcode's Devices window."),

        // MARK: Anywhere
        SafetyRule(".DS_Store", .name, .safe, "Finder's view settings for a folder. Finder makes a new one."),
        SafetyRule("node_modules", .name, .safe, "JavaScript packages for a project. Running npm install brings them back."),
        SafetyRule("__pycache__", .name, .safe, "Compiled Python files. Python makes them again."),
        SafetyRule("DerivedData", .name, .safe, "Xcode build files. Xcode rebuilds them."),
        SafetyRule(".build", .name, .safe, "Swift build output. Rebuilt the next time you build."),
        SafetyRule(".git", .name, .protected, "The full history of a code project. Deleting it loses every commit that isn't pushed."),
        SafetyRule("*.pkg", .name, .safe, "An installer package. Not needed once the app is installed."),
        SafetyRule("*.xip", .name, .safe, "A compressed installer, such as Xcode. Not needed once it's installed."),
        SafetyRule("*.dmg", .name, .checkFirst, "A disk image. Usually an installer you no longer need, but it could also be a backup or an encrypted volume."),
    ]
}
