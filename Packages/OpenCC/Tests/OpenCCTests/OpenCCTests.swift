import OpenCC
import Testing

@Test func basicTraditionalToSimplifiedWithRegionalPhrases() {
    let input = "數百年後的未來世界，人工智慧（AI）機器人掌治了這個地球，使用滑鼠、軟體與記憶體儲存於隨身碟。"
    let expected = "数百年后的未来世界，人工智能（AI）机器人掌治了这个地球，使用鼠标、软件与内存保存于U盘。"
    let plain = ChineseConverter.tw2sp.convert(input)
    let mapped = ChineseConverter.tw2sp.convertWithMapping(input)
    #expect(plain == expected)
    #expect(mapped.text == expected)
    #expect(mapped.offsetMap.canonicalToDisplay(input.utf16.count) == expected.utf16.count)
    #expect(mapped.offsetMap.displayToCanonical(expected.utf16.count) == input.utf16.count)
}

@Test func offsetMapHandlesVariableLengthRegionalPhrases() {
    let input = "我的記憶體與隨身碟壞了"
    let mapped = ChineseConverter.tw2sp.convertWithMapping(input)
    #expect(mapped.text == "我的内存与U盘坏了")
    let map = mapped.offsetMap

    #expect(map.canonicalRangeToDisplay(0..<2) == 0..<2)
    #expect(map.canonicalRangeToDisplay(2..<5) == 2..<4)
    #expect(map.canonicalRangeToDisplay(3..<4) == 2..<4)
    #expect(map.canonicalRangeToDisplay(5..<6) == 4..<5)
    #expect(map.canonicalRangeToDisplay(6..<9) == 5..<7)
    #expect(map.canonicalRangeToDisplay(9..<11) == 7..<9)

    #expect(map.displayRangeToCanonical(0..<2) == 0..<2)
    #expect(map.displayRangeToCanonical(2..<4) == 2..<5)
    #expect(map.displayRangeToCanonical(2..<3) == 2..<5)
    #expect(map.displayRangeToCanonical(4..<5) == 5..<6)
    #expect(map.displayRangeToCanonical(5..<7) == 6..<9)
    #expect(map.displayRangeToCanonical(7..<9) == 9..<11)
}

@Test func offsetMapPreservesSubWordOffsetsForEqualLengthPhrases() {
    let input = "人工智慧與印表機"
    let mapped = ChineseConverter.tw2sp.convertWithMapping(input)
    #expect(mapped.text == "人工智能与打印机")
    #expect(mapped.offsetMap.isIdentity)
    for i in 0...input.utf16.count {
        #expect(mapped.offsetMap.canonicalToDisplay(i) == i)
        #expect(mapped.offsetMap.displayToCanonical(i) == i)
    }
}

@Test func offsetMapHandlesSurrogatePairsAndEmoji() {
    let input = "🚀隨身碟😀記憶體"
    let mapped = ChineseConverter.tw2sp.convertWithMapping(input)
    #expect(mapped.text == "🚀U盘😀内存")
    let map = mapped.offsetMap

    #expect(map.canonicalToDisplay(0) == 0)
    #expect(map.canonicalToDisplay(2) == 2)
    #expect(map.canonicalRangeToDisplay(2..<5) == 2..<4)
    #expect(map.canonicalRangeToDisplay(5..<7) == 4..<6)
    #expect(map.canonicalRangeToDisplay(7..<10) == 6..<8)
    #expect(map.displayRangeToCanonical(6..<8) == 7..<10)
}

@Test func offsetMapPartitionPropertyAcrossArbitrarySplits() {
    let input = "這裡有一台電腦、一個隨身碟、兩條記憶體，以及人工智慧軟體。"
    let mapped = ChineseConverter.tw2sp.convertWithMapping(input)
    let map = mapped.offsetMap
    let dstUnits = Array(mapped.text.utf16)

    let splits = [0, 3, 7, 10, 11, 13, 16, 17, 19, 25, input.utf16.count]
    var reconstructed: [UInt16] = []
    for i in 0..<(splits.count - 1) {
        let a = map.canonicalToDisplay(splits[i], boundary: .start)
        let b = map.canonicalToDisplay(splits[i + 1], boundary: .start)
        #expect(a <= b)
        reconstructed.append(contentsOf: dstUnits[a..<b])
    }
    #expect(String(decoding: reconstructed, as: UTF16.self) == mapped.text)
}

@Test func traditionalChineseDetection() {
    let traditional = "那是我看過的機器人當中，最美的一個。當天色從火紅的金黃逐漸變成深海的靛藍，它展開巨大的翅膀，悄然無息地從天而降。"
    let simplified = "那是我看过的机器人当中，最美的一个。当天色从火红的金黄逐渐变成深海的靛蓝，它展开巨大的翅膀，悄然无息地从天而降。"
    let japanese = "これは日本語の文章です。人工知能とロボットの物語について話します。"
    let english = "This is an English paragraph with no Chinese characters."

    #expect(ChineseConverter.isTraditionalChinese(traditional))
    #expect(!ChineseConverter.isTraditionalChinese(simplified))
    #expect(!ChineseConverter.isTraditionalChinese(japanese))
    #expect(!ChineseConverter.isTraditionalChinese(english))
}

@Test func emptyAndAsciiInput() {
    let empty = ChineseConverter.tw2sp.convertWithMapping("")
    #expect(empty.text == "")
    #expect(empty.offsetMap.isIdentity)

    let ascii = ChineseConverter.tw2sp.convertWithMapping("Hello, OpenCC 123!")
    #expect(ascii.text == "Hello, OpenCC 123!")
    #expect(ascii.offsetMap.isIdentity)
}

@Test func punctuationTextDictionaryConversion() {
    let input = "皮耶‧西蒙說：「這是『隨身碟』與﹁記憶體﹂！」"
    let expected = "皮耶·西蒙说：“这是‘U盘’与“内存”！”"
    let plain = ChineseConverter.tw2spWithPunctuation.convert(input)
    let mapped = ChineseConverter.tw2spWithPunctuation.convertWithMapping(input)
    #expect(plain == expected)
    #expect(mapped.text == expected)
    #expect(mapped.offsetMap.canonicalToDisplay(input.utf16.count) == expected.utf16.count)
    #expect(mapped.offsetMap.displayToCanonical(expected.utf16.count) == input.utf16.count)
    #expect(mapped.offsetMap.canonicalRangeToDisplay(11..<14) == 11..<13)
    #expect(mapped.offsetMap.displayRangeToCanonical(11..<13) == 11..<14)
    #expect(ChineseConverter.tw2sp.convert("「測試」") == "「测试」")
}
