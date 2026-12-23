// Package base64 encodes with the standard alphabet and padding.
package base64

const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

func EncodeToString(src string) string {
	out := make([]byte, 0, (len(src)+2)/3*4)
	i := 0
	for ; i+3 <= len(src); i += 3 {
		v := uint32(src[i])<<16 | uint32(src[i+1])<<8 | uint32(src[i+2])
		out = append(out, alphabet[v>>18], alphabet[v>>12&63], alphabet[v>>6&63], alphabet[v&63])
	}
	switch len(src) - i {
	case 1:
		v := uint32(src[i]) << 16
		out = append(out, alphabet[v>>18], alphabet[v>>12&63], '=', '=')
	case 2:
		v := uint32(src[i])<<16 | uint32(src[i+1])<<8
		out = append(out, alphabet[v>>18], alphabet[v>>12&63], alphabet[v>>6&63], '=')
	}
	return string(out)
}
