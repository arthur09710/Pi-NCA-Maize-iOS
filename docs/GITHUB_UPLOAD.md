# 上传到 GitHub

本目录按论文配套代码仓库整理，公开 App 源码及部署模型，不公开研究数据。
全部模型和 App 源码统一位于 `src/PlantDiseaseDetector/`。

## 上传前

1. 解压压缩包，进入 `maize-pinca-ios` 文件夹。
2. 在 GitHub 新建 Public 仓库。不要勾选另建 README、许可证或 .gitignore，以免与本包冲突。
3. 上传本文件夹里面的内容，让根目录直接显示 README.md、LICENSE、config、data、docs 和 src。
4. 不要上传以前的完整原包、研究图片、结果导出文件或个人凭据。

## 推荐使用 GitHub Desktop 或 Git

本包中的 `YOLO11s.mlpackage/Data/com.apple.CoreML/weights/weight.bin`
约为 37.68 MB，超过 GitHub 网页单文件 25 MiB 的上传限制。
直接在网页拖入完整文件夹会导致这个模型文件无法正常上传。
不要把模型拆成多个文件，也不要只上传外面的压缩包代替正常仓库目录。

GitHub Desktop 可将解压后的文件夹添加为本地仓库，再发布为 Public 仓库。
当前最大单文件小于 Git 常规推送的 100 MiB 限制；本包没有预设 Git LFS。

也可在文件夹内执行下列命令，将 USERNAME 和 REPOSITORY 替换为自己的仓库：

```bash
git init
git add .
git commit -m "Add Pi-NCA iOS application source and deployment models"
git branch -M main
git remote add origin https://github.com/USERNAME/REPOSITORY.git
git push -u origin main
```

命令示例适用于尚未初始化、远端为空的新仓库；首次推送需使用自己的 GitHub 身份认证。

## 上传后检查

- 根目录能直接显示 README。
- `src/PlantDiseaseDetector/` 中包含 Swift 源码、工程和完整模型目录。
- YOLO 的 weight.bin 已上传成功，而非遗漏的空目录。
- `data/` 中只有 README.md。
- 没有原始叶片图片、病斑掩膜、专家评级表、账号密码或个人签名文件。
- 不要在 GitHub 页面另外选用 MIT 许可证，以免与当前权利声明冲突。

## 权利说明

当前 LICENSE 是保留所有权利的源码可见声明，不是 MIT 或其他开源许可证。
商业使用须事先取得相关著作权人的书面授权，其他超出法律和平台条款允许范围的
复用也需要另行授权。第三方组件仍遵守其原有许可。本包未擅自填写著作权人姓名、
软著登记号或商业授权联系方式。

公开 GitHub 仓库允许他人按平台条款浏览和 fork；这并不等于授予其 MIT 式商业使用授权。

参考：
- https://docs.github.com/en/repositories/working-with-files/managing-files/adding-a-file-to-a-repository
- https://docs.github.com/en/repositories/working-with-files/managing-large-files/about-large-files-on-github
- https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository
