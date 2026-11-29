import XCTest
@testable import ArkRemote

final class HashTests: XCTestCase {
    func testMD5Vectors() {
        XCTAssertEqual(Hash.md5Hex([]), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(Hash.md5Hex(Array("abc".utf8)), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(Hash.md5Hex(Array("森空岛签名".utf8)), "74dc9b3c0013cc31535a4095f65df4d5")
    }

    func testSHA256Vectors() {
        XCTAssertEqual(Hash.hex(Hash.sha256([])), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(Hash.hex(Hash.sha256(Array("abc".utf8))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(
            Hash.hex(Hash.sha256(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        )
        XCTAssertEqual(
            Hash.hex(Hash.sha256([0, 1, 128, 255])),
            "0ff830e8c68aca18063bce54c3191d5c116a2dfe33249538b252746cb777ef10"
        )
    }

    func testHMACSHA256RFC4231AndSklandCombo() {
        XCTAssertEqual(
            Hash.hmacSHA256Hex(key: Array(repeating: UInt8(0x0b), count: 20), message: Array("Hi There".utf8)),
            "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"
        )
        XCTAssertEqual(
            Hash.hmacSHA256Hex(key: Array("Jefe".utf8), message: Array("what do ya want for nothing?".utf8)),
            "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
        )
        XCTAssertEqual(
            Hash.hmacSHA256Hex(
                key: Array(repeating: UInt8(0xaa), count: 131),
                message: Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8)
            ),
            "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"
        )
        XCTAssertEqual(
            Hash.hmacSHA256Hex(key: [], message: Array("abc".utf8)),
            "fd7adb152c05ef80dccf50a1fa4c05d5a3ec6da95575fc312ae7c5d091836351"
        )
        let inner = Hash.hmacSHA256Hex(key: Array("测试token".utf8), message: Array("/api/v1/game/player/info1700000000{}".utf8))
        XCTAssertEqual(Hash.md5Hex(Array(inner.utf8)), "b5df178b07411fbaaf516360371a6cdd")
    }
}
