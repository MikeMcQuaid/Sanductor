/// Concurrent readers of the same inputs await one operation. A later read
/// starts fresh once the operation completes, including after a failure.
actor SharedReads<Value: Sendable, Failure: Error> {
    // MARK: Internal

    func run(
        key: [String], read: @escaping @Sendable () async throws(Failure) -> Value,
    ) async throws(Failure) -> Value {
        try await start(key: key, read: read).value.get()
    }

    func start(
        key: [String], read: @escaping @Sendable () async throws(Failure) -> Value,
    ) -> Task<Result<Value, Failure>, Never> {
        if let task = pending[key] {
            return task
        }
        let task = Task<Result<Value, Failure>, Never> {
            defer { pending[key] = nil }
            do throws(Failure) {
                return try await .success(read())
            } catch {
                return .failure(error)
            }
        }
        pending[key] = task
        return task
    }

    // MARK: Private

    private var pending: [[String]: Task<Result<Value, Failure>, Never>] = [:]
}
