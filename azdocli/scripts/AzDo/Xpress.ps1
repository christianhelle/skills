# MS-XCA plain LZ77 (XPRESS), not the separate XPRESS Huffman format.
function Expand-XpressLz77Internal {
    param([byte[]] $Data)
    if ($Data.Length -lt 5) { throw 'Compressed XPRESS data is too small' }
    $buffer = New-Object byte[] ([Math]::Max(64, $Data.Length * 4))
    $inputOffset = 0
    $outputOffset = 0
    [long]$flags = 0
    $bits = 0
    $nibbleOffset = -1
    while ($true) {
        if ($bits -eq 0) {
            if ($inputOffset + 4 -gt $Data.Length) { break }
            $flags = [long][BitConverter]::ToUInt32($Data, $inputOffset)
            $inputOffset += 4
            $bits = 32
        }
        $bits--
        if ((($flags -shr $bits) -band 1) -eq 0) {
            if ($inputOffset -ge $Data.Length) { break }
            if ($outputOffset -eq $buffer.Length) {
                $grown = New-Object byte[] ($buffer.Length * 2)
                [Array]::Copy($buffer, $grown, $buffer.Length)
                $buffer = $grown
            }
            $buffer[$outputOffset++] = $Data[$inputOffset++]
            continue
        }
        if ($inputOffset + 2 -gt $Data.Length) { break }
        $match = [int][BitConverter]::ToUInt16($Data, $inputOffset)
        $inputOffset += 2
        $distance = ($match -shr 3) + 1
        [long]$length = $match -band 7
        if ($length -eq 7) {
            if ($nibbleOffset -ge 0) {
                $length = $Data[$nibbleOffset] -shr 4
                $nibbleOffset = -1
            } else {
                if ($inputOffset -ge $Data.Length) { throw 'Truncated XPRESS length nibble' }
                $nibbleOffset = $inputOffset
                $length = $Data[$inputOffset++] -band 15
            }
            if ($length -eq 15) {
                if ($inputOffset -ge $Data.Length) { throw 'Truncated XPRESS length extension' }
                $length = $Data[$inputOffset++]
                if ($length -eq 255) {
                    if ($inputOffset + 2 -gt $Data.Length) { throw 'Truncated XPRESS 16-bit length' }
                    $length = [long][BitConverter]::ToUInt16($Data, $inputOffset)
                    $inputOffset += 2
                    if ($length -eq 0) {
                        if ($inputOffset + 4 -gt $Data.Length) { throw 'Truncated XPRESS 32-bit length' }
                        $length = [long][BitConverter]::ToUInt32($Data, $inputOffset)
                        $inputOffset += 4
                    }
                    if ($length -lt 22) { throw 'Invalid XPRESS extended length' }
                    $length -= 22
                }
                $length += 15
            }
            $length += 7
        }
        $length += 3
        if ($distance -gt $outputOffset) { throw "XPRESS match offset $distance exceeds available output $outputOffset" }
        $needed = $outputOffset + $length
        if ($needed -gt 0x7FFFFFC7) { throw 'Decompressed XPRESS data exceeds the supported buffer size' }
        if ($needed -gt $buffer.Length) {
            $size = [Math]::Min(0x7FFFFFC7, [Math]::Max($needed, [long]$buffer.Length * 2))
            $grown = New-Object byte[] ([int]$size)
            [Array]::Copy($buffer, $grown, $buffer.Length)
            $buffer = $grown
        }
        # Grow an overlapping match by copying successively larger repeated blocks.
        $copied = 0
        while ($copied -lt $length) {
            $count = [int][Math]::Min($distance + $copied, $length - $copied)
            [Array]::Copy($buffer, $outputOffset - $distance, $buffer, $outputOffset + $copied, $count)
            $copied += $count
        }
        $outputOffset += [int]$length
    }
    $result = New-Object byte[] $outputOffset
    [Array]::Copy($buffer, $result, $outputOffset)
    , $result
}
