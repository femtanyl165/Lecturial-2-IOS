import Foundation
import zlib
import CryptoKit

enum PackCodec {
    static func transform(_ input: Data, limit: Int, gzip: Bool = false, encode: Bool = false) throws -> Data {
        guard !input.isEmpty, input.count < Int(UInt32.max), limit > 0 else { throw URLError(.cannotDecodeContentData) }
        var stream = z_stream()
        let bytes = Int32(MemoryLayout<z_stream>.size)
        let result = encode
            ? deflateInit2_(&stream,Z_DEFAULT_COMPRESSION,Z_DEFLATED,31,8,Z_DEFAULT_STRATEGY,ZLIB_VERSION,bytes)
            : inflateInit2_(&stream,gzip ? 31 : -15,ZLIB_VERSION,bytes)
        guard result == Z_OK else { throw URLError(.cannotDecodeContentData) }
        defer { if encode { deflateEnd(&stream) } else { inflateEnd(&stream) } }
        var data = Data(count:limit+1)
        let status = input.withUnsafeBytes { src in
            data.withUnsafeMutableBytes { dst -> Int32 in
                stream.next_in = UnsafeMutablePointer(mutating:src.bindMemory(to:UInt8.self).baseAddress)
                stream.avail_in = UInt32(src.count)
                stream.next_out = dst.bindMemory(to:UInt8.self).baseAddress
                stream.avail_out = UInt32(dst.count)
                return encode ? deflate(&stream,Z_FINISH) : inflate(&stream,Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.avail_in == 0, stream.total_out <= limit else { throw URLError(.cannotDecodeContentData) }
        data.count = Int(stream.total_out)
        return data
    }
    static func decrypt(_ blob:Data,key:Data) throws -> Data {
        guard key.count == 32, blob.count >= 28, blob.count < 64*1024*1024 else { throw URLError(.cannotDecodeContentData) }
        return try AES.GCM.open(AES.GCM.SealedBox(combined:blob),using:SymmetricKey(data:key),authenticating:Data("lecturial-navi-pack-v1".utf8))
    }
    // Read only the original generator's local entries, never write plaintext to the filesystem.
    static func mapFiles(_ zip:Data) throws -> [String:Data] {
        let wanted = Set(["meta.json","places.json"] + (1...3).flatMap { ["floor\($0).bin","nav\($0).u16"] })
        var files:[String:Data] = [:], offset = 0, total = 0
        let invalid = URLError(.cannotDecodeContentData)
        while offset + 30 <= zip.count {
            func u16(_ i:Int) -> Int { Int(zip[offset+i]) | Int(zip[offset+i+1]) << 8 }
            func u32(_ i:Int) -> Int { u16(i) | u16(i+2) << 16 }
            if u32(0) == 0x02014b50 { break }
            guard u32(0) == 0x04034b50, u16(6) & 9 == 0 else { throw invalid }
            let nameEnd = offset+30+u16(26), start = nameEnd+u16(28), end = start+u32(18), size = u32(22)
            guard end <= zip.count else { throw invalid }
            let path = String(decoding:zip[offset+30..<nameEnd],as:UTF8.self)
            let name = String(path.dropFirst(4))
            if path.hasPrefix("map/"), wanted.contains(name) {
                total += size
                guard files[name] == nil, size > 0, size <= 24*1024*1024, total <= 80*1024*1024, [0,8].contains(u16(8)) else { throw invalid }
                let input = zip.subdata(in:start..<end)
                let value = try u16(8) == 0 ? input : transform(input,limit:size)
                guard value.count == size, value.withUnsafeBytes({ crc32(0,$0.bindMemory(to:UInt8.self).baseAddress,UInt32(size)) }) == u32(14) else { throw invalid }
                files[name] = value
            }
            offset = end
        }
        guard files.count == wanted.count else { throw invalid }
        return files
    }
}
