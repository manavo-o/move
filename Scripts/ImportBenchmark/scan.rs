#[no_mangle]
pub unsafe extern "C" fn scan_csv(data: *mut u8, len: usize, delimiter: u8, ends: *mut usize) -> usize {
    let bytes = std::slice::from_raw_parts_mut(data, len);
    let ends = std::slice::from_raw_parts_mut(ends, len + 1);
    let (mut index, mut output, mut fields) = (0, 0, 0);
    let mut quoted = false;
    while index < len {
        let byte = bytes[index];
        index += 1;
        if byte == b'"' {
            if quoted && index < len && bytes[index] == b'"' {
                index += 1;
            } else {
                quoted = !quoted;
                continue;
            }
        } else if byte == delimiter && !quoted {
            ends[fields] = output;
            fields += 1;
            continue;
        }
        bytes[output] = byte;
        output += 1;
    }
    if quoted {
        return 0;
    }
    ends[fields] = output;
    fields + 1
}
