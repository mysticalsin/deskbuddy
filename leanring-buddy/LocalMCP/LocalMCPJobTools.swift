//
//  LocalMCPJobTools.swift
//  leanring-buddy
//
//  Pure (Foundation-only) `find_jobs` and `read_job` agent tools (contract
//  §2.1): let one background job look up what earlier jobs did and read
//  their report and output files.
//
//  The tools never see `AgentJobsController`; they read plain
//  `LocalMCPJobRecord` values from a provider closure, so the logic tests can
//  drive them without AppKit.
//
//  `nonisolated` because the app target defaults to MainActor isolation and
//  the logic tests compile this file on its own.
//

import Foundation

/// What the job tools need to know about one job.
nonisolated struct LocalMCPJobRecord: Equatable, Sendable {
    struct PlanStep: Equatable, Sendable {
        let text: String
        let status: String
    }

    let id: String
    let title: String
    /// Raw status (`running`, `done`, …).
    let status: String
    /// The task the user gave the job.
    let task: String
    let createdAt: Date
    let finishedAt: Date?
    let plan: [PlanStep]
    let workspaceURL: URL
}

nonisolated enum LocalMCPJobTools {
    static let defaultFindJobsLimit = 20
    static let maximumFindJobsLimit = 50
    static let maximumReportCharacterCount = 40_000
    static let maximumListedOutputFileCount = 200

    typealias JobRecordsProvider = @Sendable () async -> [LocalMCPJobRecord]

    static func toolDefinitions(jobRecordsProvider: @escaping JobRecordsProvider) -> [LocalMCPToolDefinition] {
        [
            LocalMCPToolDefinition(
                name: "find_jobs",
                description: "Find the user's background jobs (this one included), newest first. Optional query matches the job title or task, case-insensitive. Use read_job to see a job's report and files.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "query": .object(["type": .string("string"), "description": .string("Text to look for in the title or task.")]),
                        "limit": .object(["type": .string("integer"), "minimum": .integer(1), "maximum": .integer(maximumFindJobsLimit)]),
                    ]),
                    "additionalProperties": .bool(false),
                ]),
                handler: { toolArguments in
                    findJobs(arguments: toolArguments, jobRecords: await jobRecordsProvider())
                }
            ),
            LocalMCPToolDefinition(
                name: "read_job",
                description: "Read one background job: its task, status, plan, report.md and the files it saved in output/ (paths relative to its workspace).",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "job": .object(["type": .string("string"), "description": .string("The job id from find_jobs.")]),
                    ]),
                    "required": .array([.string("job")]),
                    "additionalProperties": .bool(false),
                ]),
                handler: { toolArguments in
                    readJob(arguments: toolArguments, jobRecords: await jobRecordsProvider())
                }
            ),
        ]
    }

    // MARK: - find_jobs

    static func findJobs(arguments: LocalMCPJSONValue, jobRecords: [LocalMCPJobRecord]) -> LocalMCPToolResult {
        var queryText: String?
        if let queryValue = arguments["query"], queryValue != .null {
            guard let providedQueryText = queryValue.stringValue else {
                return .failure("find_jobs: query must be a string.")
            }
            let trimmedQueryText = providedQueryText.trimmingCharacters(in: .whitespacesAndNewlines)
            queryText = trimmedQueryText.isEmpty ? nil : trimmedQueryText
        }

        var resultLimit = defaultFindJobsLimit
        if let limitValue = arguments["limit"], limitValue != .null {
            guard let requestedLimit = limitValue.integerValue, requestedLimit >= 1 else {
                return .failure("find_jobs: limit must be a whole number from 1 to \(maximumFindJobsLimit).")
            }
            resultLimit = min(requestedLimit, maximumFindJobsLimit)
        }

        let matchingJobRecords = jobRecords
            .filter { jobRecord in
                guard let queryText else { return true }
                return jobRecord.title.range(of: queryText, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    || jobRecord.task.range(of: queryText, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(resultLimit)

        let jobSummaries: [LocalMCPJSONValue] = matchingJobRecords.map { jobRecord in
            var jobSummary: [String: LocalMCPJSONValue] = [
                "id": .string(jobRecord.id),
                "title": .string(jobRecord.title),
                "status": .string(jobRecord.status),
                "createdAt": .string(isoTimestamp(jobRecord.createdAt)),
            ]
            if let finishedAt = jobRecord.finishedAt {
                jobSummary["finishedAt"] = .string(isoTimestamp(finishedAt))
            }
            return .object(jobSummary)
        }
        return .success(.object(["jobs": .array(jobSummaries)]))
    }

    // MARK: - read_job

    static func readJob(arguments: LocalMCPJSONValue, jobRecords: [LocalMCPJobRecord]) -> LocalMCPToolResult {
        guard let requestedJobID = arguments["job"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !requestedJobID.isEmpty else {
            return .failure("read_job needs job: a job id from find_jobs.")
        }
        guard let jobRecord = jobRecords.first(where: { $0.id == requestedJobID }) else {
            return .failure("No job with id \(requestedJobID). Use find_jobs to list jobs.")
        }

        var jobDetails: [String: LocalMCPJSONValue] = [
            "id": .string(jobRecord.id),
            "title": .string(jobRecord.title),
            "status": .string(jobRecord.status),
            "task": .string(jobRecord.task),
            "plan": .array(jobRecord.plan.map { planStep in
                .object(["text": .string(planStep.text), "status": .string(planStep.status)])
            }),
            "outputFiles": .array(listOutputFilePaths(workspaceURL: jobRecord.workspaceURL).map { .string($0) }),
            "workspace": .string(jobRecord.workspaceURL.path),
        ]
        if let reportText = readReport(workspaceURL: jobRecord.workspaceURL) {
            jobDetails["report"] = .string(reportText)
        }
        return .success(.object(jobDetails))
    }

    /// `report.md`, cut to 40 000 characters with a note when longer.
    static func readReport(workspaceURL: URL) -> String? {
        let reportFileURL = workspaceURL.appendingPathComponent("report.md", isDirectory: false)
        guard let reportText = try? String(contentsOf: reportFileURL, encoding: .utf8) else { return nil }
        guard reportText.count > maximumReportCharacterCount else { return reportText }
        return String(reportText.prefix(maximumReportCharacterCount)) + "\n\n[report.md is longer; read the file for the rest]"
    }

    /// Regular files under `output/`, as paths relative to the workspace
    /// (`output/summary.pdf`), sorted, hidden files skipped, at most 200.
    static func listOutputFilePaths(workspaceURL: URL) -> [String] {
        let outputFolderURL = workspaceURL.appendingPathComponent("output", isDirectory: true)
        guard let outputEnumerator = FileManager.default.enumerator(
            at: outputFolderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let resolvedOutputFolderPath = outputFolderURL.resolvingSymlinksInPath().path
        var relativeOutputFilePaths: [String] = []
        for case let enumeratedFileURL as URL in outputEnumerator {
            let isRegularFile = (try? enumeratedFileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isRegularFile else { continue }
            let resolvedFilePath = enumeratedFileURL.resolvingSymlinksInPath().path
            guard resolvedFilePath.hasPrefix(resolvedOutputFolderPath + "/") else { continue }
            relativeOutputFilePaths.append("output/" + String(resolvedFilePath.dropFirst(resolvedOutputFolderPath.count + 1)))
        }
        return Array(relativeOutputFilePaths.sorted().prefix(maximumListedOutputFileCount))
    }

    static func isoTimestamp(_ date: Date) -> String {
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]
        return isoFormatter.string(from: date)
    }
}
