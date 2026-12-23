// CJKTokenizer+Emission.swift
// cjkfts5
//
// 零拷贝与栈上 UTF-8 字节编码发射辅助扩展

import GRDB
#if canImport(GRDBSQLite)
import GRDBSQLite
#elseif canImport(SQLite3)
import SQLite3
#endif

extension CJKTokenizer {

    /// 将 `pText[byteStart..<byteEnd]` 直接作为 token 传给 FTS5 回调（零拷贝，零分配）。
    @inline(__always)
    func emitRaw(
        pText: UnsafePointer<CChar>,
        byteStart: Int,
        byteEnd: Int,
        flags: CInt,
        callback: @escaping FTS5TokenCallback,
        context: UnsafeMutableRawPointer?
    ) -> CInt {
        return callback(
            context,
            flags,
            pText.advanced(by: byteStart),
            CInt(byteEnd - byteStart),
            CInt(byteStart),
            CInt(byteEnd)
        )
    }

    /// 在栈上将两个 CJK 码点编码为 UTF-8 后传递给回调（零堆分配）。
    @inline(__always)
    func withEncodedBigramUTF8<R>(
        cp0: UInt32,
        cp1: UInt32,
        _ body: (UnsafePointer<UInt8>, Int) -> R
    ) -> R {
        var buf = (UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0))
        return withUnsafeMutablePointer(to: &buf) { ptr in
            let rawPtr = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: UInt8.self)
            let len0 = encodeUTF8(cp0, into: rawPtr)
            let len1 = encodeUTF8(cp1, into: rawPtr.advanced(by: len0))
            return body(UnsafePointer(rawPtr), len0 + len1)
        }
    }

    /// 将两个折叠后的 CJK 码点在栈上编码为 UTF-8 并发射（零堆分配）。
    @inline(__always)
    func emitFoldedBigram(
        cp0: UInt32,
        cp1: UInt32,
        byteStart: Int,
        byteEnd: Int,
        callback: FTS5TokenCallback,
        context: UnsafeMutableRawPointer?
    ) -> CInt {
        return withEncodedBigramUTF8(cp0: cp0, cp1: cp1) { utf8Ptr, totalLen in
            utf8Ptr.withMemoryRebound(to: CChar.self, capacity: totalLen) { cStr in
                callback(context, 0, cStr, CInt(totalLen), CInt(byteStart), CInt(byteEnd))
            }
        }
    }

    /// 将单个折叠后的 CJK 码点在栈上编码为 UTF-8 并发射（零堆分配）。
    @inline(__always)
    func emitFoldedUnigram(
        cp: UInt32,
        flags: CInt,
        byteStart: Int,
        byteEnd: Int,
        callback: FTS5TokenCallback,
        context: UnsafeMutableRawPointer?
    ) -> CInt {
        var buf = (UInt8(0), UInt8(0), UInt8(0), UInt8(0))
        return withUnsafeMutablePointer(to: &buf) { ptr in
            let rawPtr = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: UInt8.self)
            let totalLen = encodeUTF8(cp, into: rawPtr)
            return UnsafePointer(rawPtr).withMemoryRebound(to: CChar.self, capacity: totalLen) { cStr in
                callback(context, flags, cStr, CInt(totalLen), CInt(byteStart), CInt(byteEnd))
            }
        }
    }

    /// 在栈上直接将码点编码为 UTF-8。
    @inline(__always)
    func encodeUTF8(_ v: UInt32, into buffer: UnsafeMutablePointer<UInt8>) -> Int {
        if v <= 0x7F {
            buffer[0] = UInt8(v)
            return 1
        } else if v <= 0x7FF {
            buffer[0] = UInt8(0xC0 | (v >> 6))
            buffer[1] = UInt8(0x80 | (v & 0x3F))
            return 2
        } else if v <= 0xFFFF {
            buffer[0] = UInt8(0xE0 | (v >> 12))
            buffer[1] = UInt8(0x80 | ((v >> 6) & 0x3F))
            buffer[2] = UInt8(0x80 | (v & 0x3F))
            return 3
        } else {
            buffer[0] = UInt8(0xF0 | (v >> 18))
            buffer[1] = UInt8(0x80 | ((v >> 12) & 0x3F))
            buffer[2] = UInt8(0x80 | ((v >> 6) & 0x3F))
            buffer[3] = UInt8(0x80 | (v & 0x3F))
            return 4
        }
    }

    @inline(__always)
    func emitCJKBigram(
        cp0: UInt32, cp1: UInt32,
        orig0: UInt32, orig1: UInt32,
        byteStart: Int, byteEnd: Int,
        pText: UnsafePointer<CChar>,
        callback: FTS5TokenCallback,
        context: UnsafeMutableRawPointer?
    ) -> CInt {
        if orig0 != cp0 || orig1 != cp1 {
            return emitFoldedBigram(cp0: cp0, cp1: cp1, byteStart: byteStart, byteEnd: byteEnd, callback: callback, context: context)
        }
        return callback(context, 0, pText.advanced(by: byteStart), CInt(byteEnd - byteStart), CInt(byteStart), CInt(byteEnd))
    }

    @inline(__always)
    func emitCJKUnigram(
        cp: UInt32, orig: UInt32,
        byteStart: Int, byteEnd: Int,
        flags: CInt,
        pText: UnsafePointer<CChar>,
        callback: FTS5TokenCallback,
        context: UnsafeMutableRawPointer?
    ) -> CInt {
        if orig != cp {
            return emitFoldedUnigram(cp: cp, flags: flags, byteStart: byteStart, byteEnd: byteEnd, callback: callback, context: context)
        }
        return callback(context, flags, pText.advanced(by: byteStart), CInt(byteEnd - byteStart), CInt(byteStart), CInt(byteEnd))
    }
}
