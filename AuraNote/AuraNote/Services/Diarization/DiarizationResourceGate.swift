import Foundation

/// 声纹模型资源闸门：记录在途任务数，有任务时把释放 ONNX 句柄的请求推迟到最后一个任务结束。
/// - `DiarizationService` 是 actor，`await` 挂起点可重入；若在任务挂起期间直接销毁 sherpa-onnx 句柄，
///   任务恢复后会访问已释放的 C++ 对象。闸门保证句柄只在无人使用时释放。
struct DiarizationResourceGate: Equatable {
    private(set) var activeOperations = 0
    private(set) var pendingReset = false

    /// 任务开始
    mutating func begin() {
        activeOperations += 1
    }

    /// 任务结束；返回 `true` 表示调用方此时应执行被推迟的释放
    mutating func end() -> Bool {
        activeOperations = max(0, activeOperations - 1)
        guard activeOperations == 0, pendingReset else { return false }
        pendingReset = false
        return true
    }

    /// 请求释放；返回 `true` 表示可以立即释放，`false` 表示已推迟到在途任务结束
    mutating func requestReset() -> Bool {
        guard activeOperations > 0 else {
            pendingReset = false
            return true
        }
        pendingReset = true
        return false
    }
}
