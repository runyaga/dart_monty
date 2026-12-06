/// Sums entry hashes modulo 2^30, keeping each addition exact on all backends.
int combineDictEntryHash(int accumulated, int entry) =>
    (accumulated + entry) & 0x3fffffff;
