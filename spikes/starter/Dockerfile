FROM busybox:1.37
COPY index.html /www/index.html
USER 10001
CMD ["sh", "-c", "exec httpd -f -p $PORT -h /www"]
