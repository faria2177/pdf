import org.jetbrains.kotlin.gradle.dsl.JvmTarget

group = "dev.doclens.doclens"
version = "0.1.0"

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

plugins {
    id("com.android.library")
}

android {
    namespace = "dev.doclens.doclens"

    compileSdk = 34

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets {
        getByName("main") {
            java.srcDirs("src/main/kotlin")
            // The user-supplied CamScanner JNI archive is retained in
            // src/main/jniLibs for analysis, but none of its proprietary
            // binaries are referenced by Doclens. Packaging them causes
            // duplicate native libs (e.g. datastore_shared_counter.so) and
            // may override Flutter's own libflutter.so. The OpenCV AAR below
            // independently packages its supported JNI library.
            // Optional imported native binaries are explicitly opt-in.
            // Keeping them off by default preserves the working independent engine.
            val importedNativeEnabled = providers.gradleProperty("docscannerIncludeImportedNative")
                .map { it.equals("true", ignoreCase = true) }
                .getOrElse(false)
            val importedNativeRoot = "src/main/optionalNativeJniLibs"
            if (importedNativeEnabled) {
                val requiredArm64Libraries = listOf(
                    "libpagescanner.so", "libscannercs.so", "libopencv.so",
                    "libimageprocessor.so", "libmagicenhancer.so",
                    "libenhance4draft.so", "liboctopus_classifier.so",
                    "libMNN.so", "libncnn.so", "libCVNN.so", "libmainstone.so"
                )
                val missing = requiredArm64Libraries.filterNot {
                    file("$importedNativeRoot/arm64-v8a/$it").isFile
                }
                require(missing.isEmpty()) {
                    "Incomplete optional native bundle: " + missing.joinToString(", ") +
                        ". See docs/OPTIONAL_NATIVE_IMPORT.md"
                }
            }
            jniLibs.setSrcDirs(
                listOf("src/main/managedJniLibs") +
                    if (importedNativeEnabled) listOf(importedNativeRoot) else emptyList()
            )
        }
        getByName("test") {
            java.srcDirs("src/test/kotlin")
        }
    }

    defaultConfig {
        // Subject Segmentation requires Android 7.0 (API 24).
        minSdk = 24
    }

    // Compile an independently authored document-contour engine. AGP
    // packages libds_pagescanner.so automatically for each target ABI;
    // user-supplied proprietary JNI binaries remain excluded by default.
    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
        }
    }

    testOptions {
        unitTests {
            isIncludeAndroidResources = true
        }
    }

}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    val cameraxVersion = "1.3.4"
    // Offline, on-device document boundary detection. This is the same
    // OpenCV version used by the working Kotlin scanner reference project.
    implementation("org.opencv:opencv:4.10.0")
    // AI page corners (DocCornerNet, assets/doccorner). Same runtime as LaMa.
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.22.0")
    implementation("androidx.camera:camera-core:$cameraxVersion")
    implementation("androidx.camera:camera-camera2:$cameraxVersion")
    implementation("androidx.camera:camera-lifecycle:$cameraxVersion")
    implementation("androidx.camera:camera-view:$cameraxVersion")
    implementation("androidx.exifinterface:exifinterface:1.3.7")

    // ML Kit Document Scanner (Play Services-delivered module).
    // Dependency reference: https://developers.google.com/ml-kit/vision/doc-scanner/android
    implementation("com.google.android.gms:play-services-mlkit-document-scanner:16.0.0")

    // Bundle the Latin recognition model inside the APK. The earlier
    // Play-services-delivered model could be unavailable on fresh installs,
    // leaving Edit Text with a null-object error before recognition began.
    // Bundling also enables offline native orientation recognition.
    // https://developers.google.com/ml-kit/vision/text-recognition/v2/android
    implementation("com.google.mlkit:text-recognition:16.0.1")
    // On-device background removal for portraits and general foreground
    // subjects. The unbundled model may download once via Play services.
    implementation("com.google.android.gms:play-services-mlkit-subject-segmentation:16.0.0-beta1")

    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")

    testImplementation("org.jetbrains.kotlin:kotlin-test")
}
