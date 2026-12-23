import Foundation
import NIOCore

/// One command on an interactive channel opened for it and closed after: asks
/// whether Fast's kind of channel answers on this connection, apart from the
/// channels already in use on it.
enum InteractiveChannelProbe {
    static func run(_ command: String, on connection: Channel, completion: @escaping (Result<String, Error>) -> Void) {
        let executor = ChannelExecutor(connection: connection, channelKey: "probe")
        Task {
            let result = await executor.run(command: command, description: "probe")
            await executor.close()
            // The executor only borrows the connection, so it is held here
            // until the executor has finished with it.
            withExtendedLifetime(connection) {}
            completion(result)
        }
    }
}
