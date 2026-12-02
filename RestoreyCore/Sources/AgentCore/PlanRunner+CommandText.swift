import Foundation
import RestoreyCore

/// Copy as restic Command (release design, "Copy as restic command"): the plan's backup as shell text, built from the
/// invocation a backup starting now would get, so the copied command can't drift from what runs.
extension PlanRunner {
    /// The context is a backup's (`prepare`, then what `backupSlot` and `runStep` add): the same folders left out, the
    /// same estimate and the upload limit a backup starting now would have. Without secrets: no raw environment values
    /// (the text names the variables, never their values), and no S3 credentials file written (the text has key
    /// placeholders in its place). Without the marked-items keep and report files, which are made for one run. Reads no
    /// secret, starts no restic or speed test, records nothing and logs nothing. Refused, as `commandNotCopyable`, when
    /// an item in the command holds a character a terminal would read as a keystroke (`ResticCommandRefusal`).
    func resticCommandText(_ plan: Plan) async throws(AgentError) -> String {
        var context = context(credentialsFile: nil, rawEnvironment: [:])
        await addFolderLookUps(to: &context, plan: plan, quietly: true)
        context.backupEstimate = await backupEstimate(plan)
        if plan.repository.needsNetwork {
            // As `runStep` gives a backup its share, counting the backups uploading now and itself.
            context.macWideUploadLimitKiB = await resolveMacWideLimitKiB(testing: false).kiB
            context.networkedBackupsRunning = networkedUploads.count + 1
        }
        do {
            return try ResticCommandText.backup(
                plan: plan, invocation: makeInvocation(.backup, plan: plan, context: context),
                resticPath: deps.resticExecutable.path, appVersion: deps.appVersion, resticVersion: bundledResticVersion,
                otherFileSystemMountPoints: context.otherFileSystemMountPoints,
                repositoryLinkTarget: context.repositoryLinkTarget)
        } catch {
            throw .commandNotCopyable(error)
        }
    }
}
