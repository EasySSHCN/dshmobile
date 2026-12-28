# Third-party notices (Harmony APP, DshMobile)

本目录中的 `NobleHashes.ets` 与 `P256.ets` 是下列 MIT 许可开源库的**移植/精简版**
（非 npm 运行时依赖；不随 APP 安装，只作为源码编入 HAP）：

| 本仓库文件 | 来源 | 版本 | 许可 | 版权 |
|---|---|---|---|---|
| `NobleHashes.ets` | `@noble/hashes`（`src/sha2.ts`、`src/hmac.ts`、`src/hkdf.ts`、`src/pbkdf2.ts`、`src/scrypt.ts`、`src/utils.ts` 的 SHA-256/HMAC-SHA256/HKDF-SHA256/PBKDF2/scrypt 子集） | 1.8.0 | MIT | Copyright (c) 2022 Paul Miller (https://paulmillr.com) |
| `P256.ets` | `@noble/curves`（`src/nist.ts` 的 P-256 参数；`src/abstract/weierstrass.ts` 的 Renes–Costello–Batina 完备点加/倍点公式与未压缩点编解码校验） | 1.9.7 | MIT | Copyright (c) 2022 Paul Miller (https://paulmillr.com) |

移植约定：
- 只保留本项目用到的算法（SHA-256、HMAC-SHA256、HKDF-SHA256、PBKDF2-HMAC-SHA256、scrypt、P-256 群运算），
  **未引入新原语、未修改曲线参数/常量/算法公式**。
- 由于 ArkTS 严格模式不支持原库的泛型/动态类型写法，移植时改为显式 `number`/`Uint8Array`/`bigint` 与接口类型；
  算法步骤与常量逐行对应原库（见各文件头部注释与函数注释中的来源行号/函数名）。
- P-256 标量乘采用原库同款的完备点公式 + 固定 256 位二进制双倍-累加（每步同时计算倍点与点加并按位
  常量时间选择），不做秘密相关分支；JS JIT/缓存侧信道残余与 Node 端 noble-curves 同级，不宣称硬件级恒定时间。
- 主机测试 `DshMobile/apps/harmony/test/run-host-tests.mjs` 将本目录 `.ets` 原样复制为 `.ts` 并与
  `DshMobile/packages/protocol/vectors/v2-pake.json` 的 RFC 9383 / cross 向量逐字节比对；HAP 构建
  （`hvigorw assembleHap`）验证 ArkTS 编译。二者共同证明源码同源。

## MIT License

Copyright (c) 2022 Paul Miller (https://paulmillr.com)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
