<?php
declare(strict_types=1);

/**
 * Pure-PHP ISO/IEC 18004 QR Code encoder (Byte mode, ECC Level M, Versions 1-14).
 * Generates a self-contained SVG data URI locally so 2FA secrets never leave the server.
 */

function dashboard_qr_version_spec(int $version): array
{
    // [ec_per_block, g1_blocks, g1_data_cw, g2_blocks, g2_data_cw, align_coords]
    $specs = [
        1  => [10, 1, 16, 0,  0, []],
        2  => [16, 1, 28, 0,  0, [6, 18]],
        3  => [26, 1, 44, 0,  0, [6, 22]],
        4  => [18, 2, 32, 0,  0, [6, 26]],
        5  => [24, 2, 43, 0,  0, [6, 30]],
        6  => [16, 4, 27, 0,  0, [6, 34]],
        7  => [18, 4, 31, 0,  0, [6, 22, 38]],
        8  => [22, 2, 38, 2, 39, [6, 24, 42]],
        9  => [22, 3, 36, 2, 37, [6, 26, 46]],
        10 => [26, 4, 43, 1, 44, [6, 28, 50]],
        11 => [30, 1, 50, 4, 51, [6, 30, 54]],
        12 => [22, 6, 36, 2, 37, [6, 32, 58]],
        13 => [22, 8, 37, 1, 38, [6, 34, 62]],
        14 => [24, 4, 40, 5, 41, [6, 26, 46, 66]],
    ];
    return $specs[$version];
}

function dashboard_qr_choose_version(int $byte_len): int
{
    for ($v = 1; $v <= 14; $v++) {
        [, $g1_b, $g1_d, $g2_b, $g2_d] = dashboard_qr_version_spec($v);
        $data_cw = $g1_b * $g1_d + $g2_b * $g2_d;
        $count_bits = $v >= 10 ? 16 : 8;
        $cap_bytes = intdiv($data_cw * 8 - 4 - $count_bits, 8);
        if ($byte_len <= $cap_bytes) {
            return $v;
        }
    }
    throw new RuntimeException('QR payload is too large.');
}

function dashboard_qr_gf_tables(): array
{
    static $tables = null;
    if ($tables !== null) {
        return $tables;
    }
    $exp = array_fill(0, 512, 0);
    $log = array_fill(0, 256, 0);
    $x = 1;
    for ($i = 0; $i < 255; $i++) {
        $exp[$i] = $x;
        $log[$x] = $i;
        $x <<= 1;
        if (($x & 0x100) !== 0) {
            $x ^= 0x11d;
        }
    }
    for ($i = 255; $i < 512; $i++) {
        $exp[$i] = $exp[$i - 255];
    }
    $tables = [$exp, $log];
    return $tables;
}

function dashboard_qr_rs_encode(array $data, int $ec_len): array
{
    [$exp, $log] = dashboard_qr_gf_tables();
    $gen = [1];
    for ($i = 0; $i < $ec_len; $i++) {
        $next = array_fill(0, count($gen) + 1, 0);
        $alpha = $exp[$i];
        foreach ($gen as $j => $coeff) {
            $next[$j] ^= $coeff;
            if ($coeff !== 0) {
                $next[$j + 1] ^= $exp[$log[$coeff] + $log[$alpha]];
            }
        }
        $gen = $next;
    }
    $rem = array_fill(0, $ec_len, 0);
    foreach ($data as $byte) {
        $factor = $byte ^ $rem[0];
        array_shift($rem);
        $rem[] = 0;
        if ($factor !== 0) {
            $log_f = $log[$factor];
            for ($j = 0; $j < $ec_len; $j++) {
                $g = $gen[$j + 1];
                if ($g !== 0) {
                    $rem[$j] ^= $exp[$log_f + $log[$g]];
                }
            }
        }
    }
    return $rem;
}

function dashboard_qr_encode_codewords(string $text, int $version): array
{
    [$ec_len, $g1_b, $g1_d, $g2_b, $g2_d] = dashboard_qr_version_spec($version);
    $total_data_cw = $g1_b * $g1_d + $g2_b * $g2_d;
    $len = strlen($text);
    $count_bits = $version >= 10 ? 16 : 8;

    $bits = [];
    $push = static function (int $value, int $width) use (&$bits): void {
        for ($i = $width - 1; $i >= 0; $i--) {
            $bits[] = ($value >> $i) & 1;
        }
    };
    $push(0b0100, 4); // Byte mode
    $push($len, $count_bits);
    for ($i = 0; $i < $len; $i++) {
        $push(ord($text[$i]), 8);
    }
    $max_bits = $total_data_cw * 8;
    $term = min(4, $max_bits - count($bits));
    for ($i = 0; $i < $term; $i++) {
        $bits[] = 0;
    }
    while ((count($bits) % 8) !== 0) {
        $bits[] = 0;
    }

    $data_cw = [];
    $bit_count = count($bits);
    for ($i = 0; $i < $bit_count; $i += 8) {
        $byte = 0;
        for ($b = 0; $b < 8; $b++) {
            $byte = ($byte << 1) | $bits[$i + $b];
        }
        $data_cw[] = $byte;
    }
    $pad = [0xec, 0x11];
    $pad_idx = 0;
    while (count($data_cw) < $total_data_cw) {
        $data_cw[] = $pad[$pad_idx];
        $pad_idx ^= 1;
    }

    $data_blocks = [];
    $ec_blocks = [];
    $offset = 0;
    for ($i = 0; $i < $g1_b; $i++) {
        $blk = array_slice($data_cw, $offset, $g1_d);
        $offset += $g1_d;
        $data_blocks[] = $blk;
        $ec_blocks[] = dashboard_qr_rs_encode($blk, $ec_len);
    }
    for ($i = 0; $i < $g2_b; $i++) {
        $blk = array_slice($data_cw, $offset, $g2_d);
        $offset += $g2_d;
        $data_blocks[] = $blk;
        $ec_blocks[] = dashboard_qr_rs_encode($blk, $ec_len);
    }

    $interleaved = [];
    $max_data_len = max($g1_d, $g2_d);
    for ($i = 0; $i < $max_data_len; $i++) {
        foreach ($data_blocks as $blk) {
            if (isset($blk[$i])) {
                $interleaved[] = $blk[$i];
            }
        }
    }
    for ($i = 0; $i < $ec_len; $i++) {
        foreach ($ec_blocks as $blk) {
            $interleaved[] = $blk[$i];
        }
    }
    return $interleaved;
}

function dashboard_qr_format_bits(int $mask): int
{
    // ECC Level M = 0b00
    $data = (0b00 << 3) | ($mask & 7);
    $rem = $data << 10;
    for ($i = 14; $i >= 10; $i--) {
        if ((($rem >> $i) & 1) !== 0) {
            $rem ^= 0x537 << ($i - 10);
        }
    }
    return (($data << 10) | $rem) ^ 0x5412;
}

function dashboard_qr_version_bits(int $version): int
{
    $rem = $version << 12;
    for ($i = 17; $i >= 12; $i--) {
        if ((($rem >> $i) & 1) !== 0) {
            $rem ^= 0x1f25 << ($i - 12);
        }
    }
    return ($version << 12) | $rem;
}

function dashboard_qr_apply_format(array &$matrix, int $size, int $mask): void
{
    $bits = dashboard_qr_format_bits($mask);
    $coords1 = [
        [8, 0], [8, 1], [8, 2], [8, 3], [8, 4], [8, 5], [8, 7], [8, 8],
        [7, 8], [5, 8], [4, 8], [3, 8], [2, 8], [1, 8], [0, 8],
    ];
    for ($i = 0; $i < 15; $i++) {
        $bit = ($bits >> (14 - $i)) & 1;
        [$r, $c] = $coords1[$i];
        $matrix[$r][$c] = $bit;
    }
    for ($i = 0; $i < 7; $i++) {
        $matrix[$size - 1 - $i][8] = ($bits >> (14 - $i)) & 1;
    }
    $matrix[$size - 8][8] = 1; // Dark module
    for ($i = 0; $i < 8; $i++) {
        $matrix[8][$size - 8 + $i] = ($bits >> (7 - $i)) & 1;
    }
}

function dashboard_qr_penalty(array $matrix, int $size): int
{
    $penalty = 0;
    // Rule 1: adjacent modules in row/col
    for ($r = 0; $r < $size; $r++) {
        $run_r = 1;
        $run_c = 1;
        for ($i = 1; $i < $size; $i++) {
            if ($matrix[$r][$i] === $matrix[$r][$i - 1]) {
                $run_r++;
                if ($run_r === 5) {
                    $penalty += 3;
                } elseif ($run_r > 5) {
                    $penalty++;
                }
            } else {
                $run_r = 1;
            }
            if ($matrix[$i][$r] === $matrix[$i - 1][$r]) {
                $run_c++;
                if ($run_c === 5) {
                    $penalty += 3;
                } elseif ($run_c > 5) {
                    $penalty++;
                }
            } else {
                $run_c = 1;
            }
        }
    }
    // Rule 2: 2x2 blocks
    for ($r = 0; $r < $size - 1; $r++) {
        for ($c = 0; $c < $size - 1; $c++) {
            $v = $matrix[$r][$c];
            if ($v === $matrix[$r][$c + 1] && $v === $matrix[$r + 1][$c] && $v === $matrix[$r + 1][$c + 1]) {
                $penalty += 3;
            }
        }
    }
    // Rule 4: dark/light balance
    $dark = 0;
    for ($r = 0; $r < $size; $r++) {
        for ($c = 0; $c < $size; $c++) {
            $dark += $matrix[$r][$c];
        }
    }
    $total = $size * $size;
    $k = (int) floor(abs($dark * 20 - $total * 10) / $total);
    $penalty += $k * 10;
    return $penalty;
}

function dashboard_qr_build_matrix(string $text): array
{
    $version = dashboard_qr_choose_version(strlen($text));
    $size = 17 + 4 * $version;
    $matrix = array_fill(0, $size, array_fill(0, $size, 0));
    $func = array_fill(0, $size, array_fill(0, $size, false));

    $set_func = static function (int $r, int $c, int $v) use (&$matrix, &$func, $size): void {
        if ($r >= 0 && $r < $size && $c >= 0 && $c < $size) {
            $matrix[$r][$c] = $v;
            $func[$r][$c] = true;
        }
    };

    // Finder patterns + separators
    foreach ([[0, 0], [0, $size - 7], [$size - 7, 0]] as [$fr, $fc]) {
        for ($dr = -1; $dr <= 7; $dr++) {
            for ($dc = -1; $dc <= 7; $dc++) {
                $in_box = $dr >= 0 && $dr <= 6 && $dc >= 0 && $dc <= 6;
                $dark = $in_box && (
                    $dr === 0 || $dr === 6 || $dc === 0 || $dc === 6
                    || ($dr >= 2 && $dr <= 4 && $dc >= 2 && $dc <= 4)
                );
                $set_func($fr + $dr, $fc + $dc, $dark ? 1 : 0);
            }
        }
    }

    // Timing patterns
    for ($i = 8; $i < $size - 8; $i++) {
        $bit = ($i % 2 === 0) ? 1 : 0;
        $set_func(6, $i, $bit);
        $set_func($i, 6, $bit);
    }

    // Alignment patterns
    $align = dashboard_qr_version_spec($version)[5];
    $ac = count($align);
    for ($i = 0; $i < $ac; $i++) {
        for ($j = 0; $j < $ac; $j++) {
            if (($i === 0 && $j === 0) || ($i === 0 && $j === $ac - 1) || ($i === $ac - 1 && $j === 0)) {
                continue;
            }
            $ar = $align[$i];
            $ac_col = $align[$j];
            for ($dr = -2; $dr <= 2; $dr++) {
                for ($dc = -2; $dc <= 2; $dc++) {
                    $dark = max(abs($dr), abs($dc)) !== 1;
                    $set_func($ar + $dr, $ac_col + $dc, $dark ? 1 : 0);
                }
            }
        }
    }

    // Reserve format info + dark module
    for ($i = 0; $i <= 8; $i++) {
        if ($i !== 6) {
            $set_func(8, $i, 0);
            $set_func($i, 8, 0);
        }
    }
    for ($i = 0; $i < 8; $i++) {
        $set_func(8, $size - 8 + $i, 0);
        $set_func($size - 8 + $i, 8, 0);
    }
    $set_func($size - 8, 8, 1);

    // Version info (v >= 7)
    if ($version >= 7) {
        $vbits = dashboard_qr_version_bits($version);
        for ($i = 0; $i < 18; $i++) {
            $bit = ($vbits >> $i) & 1;
            $a = intdiv($i, 3);
            $b = $size - 11 + ($i % 3);
            $set_func($b, $a, $bit);
            $set_func($a, $b, $bit);
        }
    }

    // Place data + EC bits in zigzag order
    $codewords = dashboard_qr_encode_codewords($text, $version);
    $total_bits = count($codewords) * 8;
    $bit_idx = 0;
    $upward = true;
    for ($col = $size - 1; $col >= 1; $col -= 2) {
        if ($col === 6) {
            $col--;
        }
        for ($step = 0; $step < $size; $step++) {
            $row = $upward ? ($size - 1 - $step) : $step;
            for ($dc = 0; $dc < 2; $dc++) {
                $c = $col - $dc;
                if ($func[$row][$c]) {
                    continue;
                }
                $bit = 0;
                if ($bit_idx < $total_bits) {
                    $bit = ($codewords[$bit_idx >> 3] >> (7 - ($bit_idx & 7))) & 1;
                    $bit_idx++;
                }
                $matrix[$row][$c] = $bit;
            }
        }
        $upward = !$upward;
    }

    // Choose best mask (0..7)
    $best_matrix = null;
    $best_penalty = PHP_INT_MAX;
    for ($mask = 0; $mask < 8; $mask++) {
        $cand = $matrix;
        for ($r = 0; $r < $size; $r++) {
            for ($c = 0; $c < $size; $c++) {
                if ($func[$r][$c]) {
                    continue;
                }
                $flip = match ($mask) {
                    0 => (($r + $c) % 2) === 0,
                    1 => ($r % 2) === 0,
                    2 => ($c % 3) === 0,
                    3 => (($r + $c) % 3) === 0,
                    4 => ((intdiv($r, 2) + intdiv($c, 3)) % 2) === 0,
                    5 => ((($r * $c) % 2) + (($r * $c) % 3)) === 0,
                    6 => (((($r * $c) % 2) + (($r * $c) % 3)) % 2) === 0,
                    7 => (((($r + $c) % 2) + (($r * $c) % 3)) % 2) === 0,
                };
                if ($flip) {
                    $cand[$r][$c] ^= 1;
                }
            }
        }
        dashboard_qr_apply_format($cand, $size, $mask);
        $pen = dashboard_qr_penalty($cand, $size);
        if ($pen < $best_penalty) {
            $best_penalty = $pen;
            $best_matrix = $cand;
        }
    }
    return $best_matrix ?? $matrix;
}

function dashboard_qr_svg_data_uri(string $text): string
{
    $matrix = dashboard_qr_build_matrix($text);
    $size = count($matrix);
    $quiet = 4;
    $view = $size + $quiet * 2;
    $paths = [];
    for ($r = 0; $r < $size; $r++) {
        $c = 0;
        while ($c < $size) {
            if ($matrix[$r][$c] === 0) {
                $c++;
                continue;
            }
            $start = $c;
            while ($c < $size && $matrix[$r][$c] === 1) {
                $c++;
            }
            $run = $c - $start;
            $paths[] = sprintf('M%d %dh%dv1h-%dz', $start + $quiet, $r + $quiet, $run, $run);
        }
    }
    $svg = sprintf(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="220" height="220" shape-rendering="crispEdges"><rect width="%d" height="%d" fill="#ffffff"/><path fill="#10223f" d="%s"/></svg>',
        $view,
        $view,
        $view,
        $view,
        implode('', $paths)
    );
    return 'data:image/svg+xml;base64,' . base64_encode($svg);
}
