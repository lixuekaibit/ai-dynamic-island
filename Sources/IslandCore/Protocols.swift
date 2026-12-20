import Foundation

public protocol AgentDetectionSource: Sendable {
    var sourceKind: AgentSourceKind { get }
    func scanAgents() async -> [AgentInstance]
}

public protocol ApprovalResponder: Sendable {
    func respond(_ response: ApprovalResponse) async
}
