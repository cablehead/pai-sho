/* JNI names for the three calls in include/pai_sho.h, so Kotlin's Native
   object can run the pai-sho process inside the app, as the iOS app does. */

#include <jni.h>
#include "pai_sho.h"

JNIEXPORT jint JNICALL
Java_stream_cross_paisho_Native_start(JNIEnv *env, jclass cls, jstring host, jstring socket, jstring key)
{
    (void)cls;
    const char *h = (*env)->GetStringUTFChars(env, host, NULL);
    const char *s = (*env)->GetStringUTFChars(env, socket, NULL);
    const char *k = (*env)->GetStringUTFChars(env, key, NULL);
    jint code = pai_sho_start(h, s, k);
    (*env)->ReleaseStringUTFChars(env, host, h);
    (*env)->ReleaseStringUTFChars(env, socket, s);
    (*env)->ReleaseStringUTFChars(env, key, k);
    return code;
}

JNIEXPORT void JNICALL
Java_stream_cross_paisho_Native_stop(JNIEnv *env, jclass cls)
{
    (void)env;
    (void)cls;
    pai_sho_stop();
}

JNIEXPORT jint JNICALL
Java_stream_cross_paisho_Native_running(JNIEnv *env, jclass cls)
{
    (void)env;
    (void)cls;
    return pai_sho_running();
}
