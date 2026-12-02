import Foundation
import TestKit

@testable import InspireCore

struct OnnxRuntimeTests {
    // MARK: 预处理纯函数

    func testPreprocessSolidImageNormalizesEveryPixel() throws {
        // 2x2 纯红图：恒等 resize 下每个像素 R=1.0, G=B=0.0。
        var rgba: [UInt8] = []
        for _ in 0..<4 { rgba.append(contentsOf: [255, 0, 0, 255]) }
        let mean: [Float] = [0.485, 0.456, 0.406]
        let std: [Float] = [0.229, 0.224, 0.225]
        let out = try OnnxImagePreprocessor.preprocess(
            rgba: rgba, width: 2, height: 2,
            targetWidth: 2, targetHeight: 2, mean: mean, std: std)
        expectEqual(out.count, 3 * 2 * 2)
        let expectR = (1.0 - mean[0]) / std[0]
        let expectG = (0.0 - mean[1]) / std[1]
        let expectB = (0.0 - mean[2]) / std[2]
        for i in 0..<4 {
            expectLessThan(abs(out[i] - expectR), 1e-5, "R plane pixel \(i)")
            expectLessThan(abs(out[4 + i] - expectG), 1e-5, "G plane pixel \(i)")
            expectLessThan(abs(out[8 + i] - expectB), 1e-5, "B plane pixel \(i)")
        }
    }

    func testPreprocessProducesNCHWLayout() throws {
        // 2x2：R 通道四像素各不同，G/B=0；验证 NCHW 平面顺序与行主序。
        let rValues: [UInt8] = [0, 51, 102, 255]  // (0,0) (1,0) (0,1) (1,1)
        var rgba: [UInt8] = []
        for r in rValues { rgba.append(contentsOf: [r, 0, 0, 255]) }
        let out = try OnnxImagePreprocessor.preprocess(
            rgba: rgba, width: 2, height: 2,
            targetWidth: 2, targetHeight: 2,
            mean: [0, 0, 0], std: [1, 1, 1])
        for (i, r) in rValues.enumerated() {
            expectLessThan(
                abs(out[i] - Float(r) / 255.0), 1e-5, "R at NCHW index \(i)")
        }
        for i in 4..<12 {
            expectLessThan(abs(out[i]), 1e-5, "G/B planes zero at \(i)")
        }
    }

    func testPreprocessUpscalesByBilinearInterpolation() throws {
        // 1x1 白块放大到 2x2：所有目标像素 = 白色归一化值。
        let out = try OnnxImagePreprocessor.preprocess(
            rgba: [255, 255, 255, 255], width: 1, height: 1,
            targetWidth: 2, targetHeight: 2,
            mean: [0.5, 0.5, 0.5], std: [0.5, 0.5, 0.5])
        expectEqual(out.count, 12)
        for v in out {
            expectLessThan(abs(v - 1.0), 1e-5)
        }
    }

    func testPreprocessRejectsMismatchedByteCount() {
        do {
            _ = try OnnxImagePreprocessor.preprocess(
                rgba: [0, 0, 0], width: 2, height: 2,
                targetWidth: 2, targetHeight: 2)
            fail("expected invalidImage")
        } catch let OnnxPrepostError.invalidImage(detail) {
            expect(!detail.isEmpty)
        } catch {
            fail("wrong error: \(error)")
        }
    }

    // MARK: 后处理纯函数

    func testSoftmaxSumsToOneAndPreservesOrder() {
        let probs = OnnxLabelPostprocessor.softmax([1, 2, 3])
        expectEqual(probs.count, 3)
        let sum = probs.reduce(0, +)
        expectLessThan(abs(sum - 1.0), 1e-5)
        expect(probs[0] < probs[1], "ascending logits → ascending probs")
        expect(probs[1] < probs[2], "ascending logits → ascending probs")
    }

    func testSigmoidMidpointAndSaturation() {
        expectLessThan(abs(OnnxLabelPostprocessor.sigmoid(0) - 0.5), 1e-6)
        expectLessThan(abs(OnnxLabelPostprocessor.sigmoid(20) - 1.0), 1e-6)
        expectLessThan(abs(OnnxLabelPostprocessor.sigmoid(-20) - 0.0), 1e-6)
    }

    func testSelectAppliesThresholdThenTopKSorted() throws {
        // sigmoid(2)≈0.88, sigmoid(1)≈0.73, sigmoid(-1)≈0.27（阈值 0.5 过滤）。
        let objects = try OnnxLabelPostprocessor.select(
            labels: ["cat", "dog", "car"],
            logits: [1, 2, -1],
            activation: .sigmoid,
            threshold: 0.5,
            topK: 1)
        expectEqual(objects.count, 1)
        expectEqual(objects[0].label, "dog")
        expect(objects[0].confidence > 0.8, "top score is sigmoid(2)")
        expect(objects[0].confidence < 0.9, "top score is sigmoid(2)")
    }

    func testSelectSoftmaxThresholdFiltersBelow() throws {
        // softmax([0, 2]) ≈ [0.119, 0.881]；阈值 0.5 只留第二项。
        let objects = try OnnxLabelPostprocessor.select(
            labels: ["a", "b"],
            logits: [0, 2],
            activation: .softmax,
            threshold: 0.5,
            topK: 5)
        expectEqual(objects.map(\.label), ["b"])
    }

    func testSelectRejectsLabelScoreMismatch() {
        do {
            _ = try OnnxLabelPostprocessor.select(
                labels: ["a", "b"], logits: [1],
                activation: .sigmoid, threshold: 0, topK: 3)
            fail("expected labelScoreMismatch")
        } catch let OnnxPrepostError.labelScoreMismatch(l, s) {
            expectEqual(l, 2)
            expectEqual(s, 1)
        } catch {
            fail("wrong error: \(error)")
        }
    }

    // MARK: OnnxSession（降级开关下 stub）

    func testOnnxSessionInitThrowsRuntimeUnavailableWithoutDependency() {
        do {
            _ = try OnnxSession(modelPath: "/nonexistent/model.onnx")
            fail("expected OnnxRuntimeError")
        } catch let error as OnnxRuntimeError {
            #if INSPIRE_ONNX_DISABLED
            guard case .runtimeUnavailable(let detail) = error else {
                fail("expected runtimeUnavailable, got \(error)")
                return
            }
            expect(detail.contains("INSPIRE_ONNX_DISABLED"), detail)
            #else
            // 依赖已接入：缺模型文件应报 sessionCreationFailed。
            guard case .sessionCreationFailed = error else {
                fail("expected sessionCreationFailed, got \(error)")
                return
            }
            #endif
        } catch {
            fail("wrong error: \(error)")
        }
    }

    func testOnnxSessionRunThrowsWhenUnavailable() {
        // stub 下 init 必抛；直接验证协议层错误语义。
        let session = UnavailableSession()
        do {
            _ = try session.run(input: [0], shape: [1])
            fail("expected runtimeUnavailable")
        } catch let OnnxRuntimeError.runtimeUnavailable(detail) {
            expect(!detail.isEmpty)
        } catch {
            fail("wrong error: \(error)")
        }
    }

    // MARK: 输入布局（NCHW / NHWC）

    func testNchwToNhwcTransposesPlanes() throws {
        // 2x2 图，三平面取值可区分：c0=[1,2,3,4] c1=[5,6,7,8] c2=[9,10,11,12]。
        let nchw: [Float] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
        let nhwc = try OnnxImagePreprocessor.nchwToNhwc(nchw, size: 2)
        expectEqual(
            nhwc,
            [1, 5, 9, 2, 6, 10, 3, 7, 11, 4, 8, 12],
            "pixel-major with channel as last dim")
        expectThrows(try OnnxImagePreprocessor.nchwToNhwc([0, 1], size: 2))
    }

    func testInputLayoutShapes() {
        expectEqual(OnnxInputLayout.nchw.shape(batch: 1, size: 448), [1, 3, 448, 448])
        expectEqual(OnnxInputLayout.nhwc.shape(batch: 1, size: 448), [1, 448, 448, 3])
        expectEqual(OnnxInputLayout.nhwc.shape(batch: 2, size: 8), [2, 8, 8, 3])
    }
}

/// 测试替身：模拟「运行时不可用」的推理器（LocalTaggerBackend 注入用）。
struct UnavailableSession: OnnxInferring {
    func run(input: [Float], shape: [Int]) throws -> [Float] {
        throw OnnxRuntimeError.runtimeUnavailable("test stub")
    }
}
