// sparse2raw —— Android sparse 镜像 → 直接写分区（TWRP 里没有 simg2img）
//
// 为什么需要：官方线刷包的 super.img 有两种，一种 raw（260906），
// 一种 sparse（魔数 3aff26ed，例如 1.1.04.287）。TWRP 的镜像里既没有
// simg2img，也没有足够大的临时空间把 sparse 展开成 raw 再 dd
// （super 展开是 7.8~9.6 GB）。所以这里做成“边解边写”的流式工具：
// 顺序读 sparse，按块类型写到目标分区，DONT_CARE 用 BLKDISCARD 打洞。
//
// 用法:
//   sparse2raw --size in.img            打印展开后的字节数
//   sparse2raw -o /dev/block/... in.img  解到分区（也可给普通文件路径）
//   sparse2raw -n in.img                只校验头、不写
//
// 退出码 0 成功，1 参数/头错误，2 写入失败

#define _FILE_OFFSET_BITS 64
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/types.h>

#ifndef BLKDISCARD
#define BLKDISCARD _IO(0x12,119)
#endif

#define SPARSE_MAGIC 0xed26ff3a
#define CHUNK_RAW       0xCAC1
#define CHUNK_FILL      0xCAC2
#define CHUNK_DONTCARE  0xCAC3
#define CHUNK_CRC32     0xCAC4

struct sparse_header {
    uint32_t magic;
    uint16_t major_version;
    uint16_t minor_version;
    uint16_t file_hdr_sz;
    uint16_t chunk_hdr_sz;
    uint32_t blk_sz;
    uint32_t total_blks;
    uint32_t total_chunks;
    uint32_t image_checksum;
};

struct chunk_header {
    uint16_t type;
    uint16_t reserved;
    uint32_t chunk_sz;
    uint32_t total_sz;
};


static int rbuf_need(uint8_t **buf, uint32_t *cap, uint32_t need)
{
    if (*cap >= need) return 0;
    uint32_t want = need > (1u << 20) ? need : (1u << 20);
    uint8_t *p = realloc(*buf, want);
    if (!p) return 1;
    *buf = p;
    *cap = want;
    return 0;
}

static uint8_t *zero_buf;
static uint32_t zero_buf_sz;

static int write_zeros(int fd, uint64_t bytes)
{
    // FILL 分支会把 zero_buf 填成 fill 值，这里必须先清回 0
    memset(zero_buf, 0, zero_buf_sz);
    while (bytes > 0) {
        uint32_t n = bytes > zero_buf_sz ? zero_buf_sz : (uint32_t)bytes;
        if (write(fd, zero_buf, n) != (ssize_t)n) return -1;
        bytes -= n;
    }
    return 0;
}

static int write_all(int fd, const uint8_t *buf, uint32_t len)
{
    while (len > 0) {
        ssize_t r = write(fd, buf, len);
        if (r <= 0) return -1;
        buf += r;
        len -= (uint32_t)r;
    }
    return 0;
}

int main(int argc, char **argv)
{
    const char *in_path = NULL, *out_path = NULL;
    int size_only = 0, dry = 0;

    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--size")) size_only = 1;
        else if (!strcmp(argv[i], "-n")) dry = 1;
        else if (!strcmp(argv[i], "-o")) { if (++i < argc) out_path = argv[i]; else { fprintf(stderr, "-o 缺少参数\n"); return 1; } }
        else if (!strcmp(argv[i], "-h") || !strcmp(argv[i], "--help")) {
            fprintf(stderr, "用法: sparse2raw --size in.img | -o 目标 in.img | -n in.img\n");
            return 0;
        }
        else in_path = argv[i];
    }
    if (!in_path) { fprintf(stderr, "缺输入文件\n"); return 1; }

    FILE *fp = fopen(in_path, "rb");
    if (!fp) { fprintf(stderr, "打不开 %s: %s\n", in_path, strerror(errno)); return 1; }

    struct sparse_header h;
    if (fread(&h, sizeof(h), 1, fp) != 1) { fprintf(stderr, "读头失败\n"); return 1; }
    if (h.magic != SPARSE_MAGIC) { fprintf(stderr, "不是 sparse（magic=0x%08x）\n", h.magic); return 1; }
    if (h.major_version != 1) { fprintf(stderr, "不支持的 sparse 版本 %u\n", h.major_version); return 1; }
    if (h.file_hdr_sz < sizeof(h)) { fprintf(stderr, "头长度异常 %u\n", h.file_hdr_sz); return 1; }
    if (h.file_hdr_sz > sizeof(h)) {
        uint32_t skip = h.file_hdr_sz - (uint32_t)sizeof(h);
        uint8_t tmp[256];
        while (skip) { uint32_t n = skip > sizeof(tmp) ? sizeof(tmp) : skip; if (fread(tmp, 1, n, fp) != n) return 1; skip -= n; }
    }

    uint64_t raw_bytes = (uint64_t)h.total_blks * h.blk_sz;

    if (size_only) { printf("%llu\n", (unsigned long long)raw_bytes); fclose(fp); return 0; }

    if (!out_path) {
        if (!dry) { fprintf(stderr, "缺 -o 目标\n"); return 1; }
        out_path = "/dev/null";
    }

    int fd = -1, is_blk = 0;
    if (!dry) {
        fd = open(out_path, O_WRONLY | O_CREAT, 0644);
        if (fd < 0) { fprintf(stderr, "打不开输出 %s: %s\n", out_path, strerror(errno)); return 1; }
        struct stat st;
        if (fstat(fd, &st) == 0 && S_ISBLK(st.st_mode)) is_blk = 1;
    }

    zero_buf_sz = h.blk_sz ? h.blk_sz * 4 : 16384;
    if (zero_buf_sz > (1u << 20)) zero_buf_sz = 1u << 20;
    zero_buf = calloc(1, zero_buf_sz);
    if (!zero_buf) { fprintf(stderr, "内存不足\n"); return 2; }

    uint64_t out_off = 0, written = 0;
    uint32_t chunks = h.total_chunks;
    uint8_t *buf = NULL;
    uint32_t buf_cap = 0;

    fprintf(stderr, "sparse: blk=%u total_blks=%u chunks=%u raw=%llu B\n",
            h.blk_sz, h.total_blks, chunks, (unsigned long long)raw_bytes);

    while (chunks--) {
        struct chunk_header c;
        if (fread(&c, sizeof(c), 1, fp) != 1) { fprintf(stderr, "chunk 头读失败（第 %u 个）\n", h.total_chunks - chunks); return 1; }
        uint32_t payload = c.total_sz >= h.chunk_hdr_sz ? c.total_sz - h.chunk_hdr_sz : 0;
        uint64_t seg = (uint64_t)c.chunk_sz * h.blk_sz;

        switch (c.type) {
        case CHUNK_RAW: {
            if (payload < seg) { fprintf(stderr, "RAW 段长度异常\n"); return 1; }
            if (rbuf_need(&buf, &buf_cap, payload)) return 2;
            if (fread(buf, 1, payload, fp) != payload) { fprintf(stderr, "RAW 数据读失败\n"); return 1; }
            if (!dry && write_all(fd, buf, payload) != 0) { fprintf(stderr, "写失败 @%llu: %s\n", (unsigned long long)out_off, strerror(errno)); return 2; }
            out_off += seg; written += seg;
            break;
        }
        case CHUNK_FILL: {
            uint32_t fill = 0;
            if (fread(&fill, 1, 4, fp) != 4) { fprintf(stderr, "FILL 值读失败\n"); return 1; }
            if (payload > 4) { uint8_t tmp[512]; uint32_t left = payload - 4; while (left) { uint32_t n = left > sizeof(tmp) ? sizeof(tmp) : left; if (fread(tmp, 1, n, fp) != n) return 1; left -= n; } }
            if (!dry) {
                for (uint32_t i = 0; i < zero_buf_sz; i += 4) memcpy(zero_buf + i, &fill, 4);
                uint64_t left = seg;
                while (left) {
                    uint32_t n = left > zero_buf_sz ? zero_buf_sz : (uint32_t)left;
                    if (write_all(fd, zero_buf, n) != 0) { fprintf(stderr, "FILL 写失败\n"); return 2; }
                    left -= n;
                }
            }
            out_off += seg; written += seg;
            break;
        }
        case CHUNK_DONTCARE: {
            if (!dry) {
                if (is_blk) {
                    uint64_t range[2] = { out_off, seg };
                    if (ioctl(fd, BLKDISCARD, range) != 0) {
                        if (write_zeros(fd, seg) != 0) { fprintf(stderr, "DONT_CARE 写失败\n"); return 2; }
                    }
                } else {
                    if (write_zeros(fd, seg) != 0) { fprintf(stderr, "DONT_CARE 写失败\n"); return 2; }
                }
            }
            out_off += seg; written += seg;
            break;
        }
        case CHUNK_CRC32: {
            uint32_t crc = 0;
            if (fread(&crc, 1, 4, fp) != 4) { fprintf(stderr, "CRC 读失败\n"); return 1; }
            if (payload > 4) { uint8_t tmp[512]; uint32_t left = payload - 4; while (left) { uint32_t n = left > sizeof(tmp) ? sizeof(tmp) : left; if (fread(tmp, 1, n, fp) != n) return 1; left -= n; } }
            break;
        }
        default:
            fprintf(stderr, "未知 chunk 类型 0x%04x，拒绝继续\n", c.type);
            return 1;
        }
    }

    fclose(fp);
    if (!dry) { fsync(fd); close(fd); }

    if (written != raw_bytes) {
        fprintf(stderr, "写了 %llu B，但头声明 %llu B（不一致）\n",
                (unsigned long long)written, (unsigned long long)raw_bytes);
        return 2;
    }
    fprintf(stderr, "完成: %llu B\n", (unsigned long long)written);
    return 0;
}
