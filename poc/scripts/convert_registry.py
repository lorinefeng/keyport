"""将固定上游的已核对字段转换为资源模板；从不执行 TypeScript。"""
import argparse
import hashlib
import json
import pathlib
import re
import urllib.parse

parser = argparse.ArgumentParser()
parser.add_argument("source", type=pathlib.Path)
args = parser.parse_args()
data = args.source.read_bytes()
if hashlib.sha256(data).hexdigest() != "bc028252e667d185ac58df34b707c524caedf7cba7f17977e2a4ef1c69c4aa8c":
    raise SystemExit("上游文件变更，需重新审查端点与鉴权")
entry = data.decode().split('name: "DeepSeek",', 1)[1].split("\n  },", 1)[0]
models = urllib.parse.urlsplit(re.search(r'modelsUrl: "([^"]+)"', entry)[1])
if models.geturl() != "https://api.deepseek.com/models":
    raise SystemExit("模型目录地址变更")
print(json.dumps({"version": 1, "provider": "deepseek", "origin": "https://" + models.netloc,
                  "path": models.path, "header": "Authorization", "prefix": "Bearer ",
                  "docs": "https://api-docs.deepseek.com/api/list-models", "operation": "models"},
                 ensure_ascii=False, sort_keys=True, indent=2))
