// Prints board_uuid::formatUuidV5 under the RinaLink namespace for each
// argument; board_uuid_test.py compares the output with Python's uuid.uuid5.
#include "board_uuid.h"
#include <cstdio>
#include <cstring>

int main(int argc, char** argv) {
    for (int i = 1; i < argc; ++i) {
        char out[board_uuid::kTextBytes];
        board_uuid::formatUuidV5(board_uuid::kNamespace, argv[i], strlen(argv[i]), out);
        std::printf("%s %s\n", argv[i], out);
    }
    return 0;
}
