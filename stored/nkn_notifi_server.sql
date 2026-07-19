CREATE OR REPLACE PACKAGE nkn_notifi_server
IS
--
-- n1K@N 19.06.2024
-- 1) создание xml-файлов на сервере БД в указанной директории (pDIR) для СМС-оповещения о различных событиях
-- 2) отправка email о событиях в БД
-- v1.0.0 05.12.2024
--
    id_atr_dog_sms NUMBER := 10000; -- id признака депоз.договора по отправке СМС
--
-- Процедура установки признака СМС-оповещения на договор
--
    PROCEDURE Set_Dep_Sms_History(pDogident IN NUMBER, pDate IN DATE DEFAULT NULL, pStatus IN VARCHAR2 DEFAULT NULL);
    PROCEDURE Set_Dep_Sms_History(pSubject IN VARCHAR2, pDate IN DATE DEFAULT NULL, pStatus IN VARCHAR2 DEFAULT NULL);
    PROCEDURE Set_Dep_Sms_History(p_DogAcc IN VARCHAR2, pDate IN DATE DEFAULT NULL);
--
-- генерация смс-файлов
--
    PROCEDURE Gen_Dep_Sms(pDIR IN VARCHAR2, pDate IN DATE);
--
-- отправка email-письма с поддержкой аутентификации
--
  PROCEDURE Send_Mail (p_to        IN VARCHAR2,
                             p_from      IN VARCHAR2,
                             p_message   IN VARCHAR2,
                             p_subject   IN VARCHAR2,
                             p_smtp_host IN VARCHAR2,
                             p_smtp_port IN NUMBER DEFAULT 25,
                             p_login IN VARCHAR2,
                             p_passwd IN VARCHAR2);
--    
-- Авто-оповещение на email
--
  PROCEDURE Email_Notify(pFromMail IN VARCHAR2, 
                         pToMail IN VARCHAR2, 
                         pSubj IN VARCHAR2,
                         pMess IN VARCHAR2,
                         pMailServerHost IN VARCHAR2, 
                         pLogin IN VARCHAR2, 
                         pPasswd IN VARCHAR2);
END nkn_notifi_server;
/
CREATE OR REPLACE PACKAGE BODY nkn_notifi_server
IS
--
-- Процедура установки признака СМС-оповещения на договор
--
    PROCEDURE Set_Dep_Sms_History(pDogident IN NUMBER, pDate IN DATE DEFAULT NULL, pStatus IN VARCHAR2 DEFAULT NULL)
    IS
        v_tel_num CLI_PHONE.PH_NUM%TYPE;
        vDog_prizn_id NUMBER;
        cMess VARCHAR2(254);
        CURSOR cDog IS
            SELECT
                (SELECT REPLACE(PH_FULL_NUM,' ','') FROM v_CLI_phone p
                    WHERE p.iCLInum = q.IDGVCLI
                        AND NVL(SMS,'N') = 'Y'
                        AND ROWNUM = 1) AS tel_num -- номер тел. для СМС
            FROM DGV q
            WHERE q.iDGVident = pDogident;
        vStatus VARCHAR2(256);
    BEGIN
        IF pDogident IS NOT NULL THEN
            OPEN cDog;
            FETCH cDog INTO v_tel_num;
            CLOSE cDog;

            IF v_tel_num IS NOT NULL THEN
                CASE NVL(pStatus,'UNKNOWN')
                    WHEN 'UNKNOWN' THEN vStatus := 'Не определено';
                    WHEN 'IN_QUEUE' THEN vStatus := 'Находится в очереди';
                    WHEN 'NEED_REPOST' THEN vStatus := 'Требует повторной отправки';
                    WHEN 'TRANSMITED' THEN vStatus := 'Передано оператору';
                    WHEN 'SUBMIT' THEN vStatus := 'Подтверждено оператором';
                    WHEN 'REJECT' THEN vStatus := 'Отвергнуто оператором"';
                    WHEN 'DELIVERED' THEN vStatus := 'Доставлено получателю';
                    WHEN 'BUFFERED' THEN vStatus := 'Буферизировано оператором';
                    WHEN 'DELIVERED_FAILURE' THEN vStatus := 'Доставка невозможна';
                END CASE;

                cMess := vStatus || '['|| v_tel_num ||']';
                vDog_prizn_id := dog_qd.Get_iDGVAtrExtId(pDogId => pDogident);
                prizn_pkg.Set_Value(pDogident, id_atr_dog_sms, cMess);
            END IF;
        END IF;
    END;
    --
    PROCEDURE Set_Dep_Sms_History(pSubject IN VARCHAR2, pDate IN DATE DEFAULT NULL, pStatus IN VARCHAR2 DEFAULT NULL)
    IS
        viDogIdent NUMBER := REGEXP_SUBSTR(pSubject,'\d+');
    BEGIN
        IF viDogIdent IS NOT NULL THEN
            Set_Dep_Sms_History(viDogIdent,pDate,pStatus);
        END IF;
    END;
    --
    PROCEDURE Set_Dep_Sms_History(p_DogAcc IN VARCHAR2, pDate IN DATE DEFAULT NULL)
    IS
        v_iDogident NUMBER;
        CURSOR cDog IS
            SELECT
                iDGVident
            FROM DGV q
            WHERE CDGVACC = p_DogAcc;
    BEGIN
        IF p_DogAcc IS NOT NULL THEN
            OPEN cDog;
            FETCH cDog INTO v_iDogident;
            IF cDog%FOUND THEN
                Set_Dep_Sms_History(v_iDogident,pDate);
            END IF;
            CLOSE cDog;
        END IF;
    END;
--
-- была ли успешная отправка смс по указанному договору в периоде от 14 до 3-х от даты окончания
--
    FUNCTION Exists_Sms_History(pExtId IN NUMBER, pdDogEND IN DATE, pTelNum IN VARCHAR2)
    RETURN INTEGER -- 0/1
    IS
        vret INTEGER := 0;
        CURSOR cHist IS
            SELECT 1 FROM dual
             WHERE EXISTS (SELECT NULL
                            FROM PRIZN_VALUE v, PRIZN_VALUE_HISTORY h
                            WHERE v.id = h.value_id
                            AND v.attribute_id=id_atr_dog_sms
                            AND v.extend_id = pExtId
                            AND h.VALUE_DATE BETWEEN pdDogEND-14 AND pdDogEND-3
                            AND SUBSTR(h.VALUE,1,2) = 'OK'
                            AND SUBSTR(h.VALUE,4,LENGTH(SUBSTR(h.VALUE,4))-1) = pTelNum
                           )
        ;
    BEGIN
        OPEN cHist;
        FETCH cHist INTO vret;
        CLOSE cHist;

        RETURN vret;
    END;
--
-- генерация смс-файлов
--
    PROCEDURE Gen_Dep_Sms(pDIR IN VARCHAR2, pDate IN DATE)
    IS
        fHandle UTL_FILE.FILE_TYPE;
        cMess VARCHAR2(254);
        vKeyWord VARCHAR2(254) := 'deposit'; -- 05.12.2024
        CURSOR cDog IS
            -- договора с указанной датой окончания срока
            SELECT
            iDGVident
            ,IDGVATREXTID
            ,DDGVEND -- дата окончания дог.
            ,LPAD(SUBSTR(q.IDGVNUM,-4),9,'*') AS IDGVNUM -- маскированный номер дог.
            ,TO_CHAR(DOG_VALUE_P.Get_Cur_Proc_Report(q.iDGVident,q.DDGVEND+1,1),'FM9999999999990D90') AS proc -- % ставка
            ,TO_CHAR(SYSDATE,'RRRRMMDD')||'_'||TO_CHAR(SYSDATE,'HH24MISS')||'_'||SUBSTR(CDGVACC,-9)||'.xml' AS file_name -- имя файла
            ,(SELECT REPLACE(PH_FULL_NUM,' ','') FROM v_CLI_phone p WHERE p.iCLInum = q.IDGVCLI AND NVL(SMS,'N') = 'Y' AND ROWNUM = 1) AS tel_num -- номер тел. для СМС
            FROM DGV q
            WHERE IDGVSTATUS = 3 -- исполняемые
            AND DDGVEND IS NOT NULL -- со сроком окончания
            AND TRUNC(pDate) BETWEEN DDGVEND-14 AND DDGVEND-3 -- окончание от 14и до 3х дней
            ;
    BEGIN
        FOR rDog IN cDog LOOP
            IF rDog.tel_num IS NULL THEN -- если не указан номер тел. с признаком СМС
                cMess := 'Не найден телефон клиента для СМС';
            ELSIF Exists_Sms_History(rDog.IDGVATREXTID,rDog.DDGVEND,rDog.tel_num) = 0 THEN -- если ранее не было успешной отправки СМС
                fHandle := UTL_FILE.FOPEN(pDIR, rDog.file_name, 'w');
                UTL_FILE.PUT_LINE(fHandle, convert('<?xml version="1.0" encoding="windows-1251"?>', 'CL8MSWIN1251'));
                UTL_FILE.PUT_LINE(fHandle, convert('<notices xmlns="http://adapter.rainbow.bifit.com/ibank/sms-notification">', 'CL8MSWIN1251'));
                UTL_FILE.PUT_LINE(fHandle, convert('<notice>', 'CL8MSWIN1251'));
                UTL_FILE.PUT_LINE(fHandle, convert('<channel>0</channel>', 'CL8MSWIN1251'));
                UTL_FILE.PUT_LINE(fHandle, convert('<address>'|| rDog.tel_num ||'</address>', 'CL8MSWIN1251'));
                UTL_FILE.PUT_LINE(fHandle, convert('<subject>'||vKeyWord||'('|| rDog.iDGVident ||')</subject>', 'CL8MSWIN1251'));
                UTL_FILE.PUT_LINE(fHandle, convert('<body>'|| TO_CHAR(rDog.DDGVEND,'DD.MM.RRRR') ||' срок по вкладу №'|| rDog.IDGVNUM ||'. Актуальные ставки на dtb1.ru', 'CL8MSWIN1251'));
                UTL_FILE.PUT_LINE(fHandle, convert('(8888)37-25-88</body>', 'CL8MSWIN1251'));
                UTL_FILE.PUT_LINE(fHandle, convert('</notice>', 'CL8MSWIN1251'));
                UTL_FILE.PUT_LINE(fHandle, convert('</notices>', 'CL8MSWIN1251'));
                UTL_FILE.FCLOSE(fHandle);

                cMess := 'OK['|| rDog.tel_num ||']';
            END IF;
            IF cMess IS NOT NULL THEN
                -- сохраняем историю смс в доп.атрибуте
                Set_Dep_Sms_History(rDog.iDGVident,pDate);
            END IF;
        END LOOP;
    EXCEPTION WHEN OTHERS THEN
        RAISE_APPLICATION_ERROR(-20001, '[nkn_notifi_server.Gen_DOG_Sms] Ошибка генерации файлов СМС для Бифит: '||SQLERRM);
    END;
    
  PROCEDURE Send_Mail (p_to        IN VARCHAR2,
                             p_from      IN VARCHAR2,
                             p_message   IN VARCHAR2,
                             p_subject   IN VARCHAR2,
                             p_smtp_host IN VARCHAR2,
                             p_smtp_port IN NUMBER DEFAULT 25,
                             p_login IN VARCHAR2,
                             p_passwd IN VARCHAR2)
  IS

    l_mail_conn   UTL_SMTP.connection;
  BEGIN
      l_mail_conn := UTL_SMTP.open_connection(p_smtp_host, p_smtp_port);
      -- привет
      UTL_SMTP.ehlo(l_mail_conn, p_smtp_host);
      -- аутентификация
      utl_smtp.command(l_mail_conn, 'AUTH LOGIN');
      utl_smtp.command(
          l_mail_conn
          ,p_login 
      );
      utl_smtp.command(
          l_mail_conn
          ,p_passwd 
      );
      UTL_SMTP.mail(l_mail_conn, p_from);
      UTL_SMTP.rcpt(l_mail_conn, p_to);
      UTL_SMTP.open_data(l_mail_conn);
      -- передача данных: заголовки
      UTL_SMTP.write_data(l_mail_conn, 'Date: ' || TO_CHAR(SYSDATE, 'dd MM yy hh24:mi:ss', 'NLS_DATE_LANGUAGE = RUSSIAN') || UTL_TCP.crlf);
      UTL_SMTP.write_data(l_mail_conn, 'From: ' || 'UpdateVersionNotice' || UTL_TCP.crlf);
      UTL_SMTP.write_data(l_mail_conn, 'To: ' || p_to || UTL_TCP.crlf);
      UTL_SMTP.write_raw_data(l_mail_conn, UTL_RAW.cast_to_raw('Subject: '||convert(p_subject, 'CL8MSWIN1251')||utl_tcp.CRLF));
      -- передача данных: кодировки
      UTL_SMTP.write_data(l_mail_conn, 'MIME-Version: 1.0' || UTL_TCP.crlf);
      UTL_SMTP.write_data(l_mail_conn, 'Content-Type: text/plain; charset="windows-1251"' || UTL_TCP.crlf);
      UTL_SMTP.write_data(l_mail_conn, 'Content-Transfer-Encoding: 8bit' || UTL_TCP.crlf);
      -- передача данных: текст письма
      UTL_SMTP.write_raw_data(l_mail_conn, UTL_RAW.cast_to_raw(UTL_TCP.crlf || convert(p_message, 'CL8MSWIN1251')));
      UTL_SMTP.write_raw_data(l_mail_conn, UTL_RAW.cast_to_raw(UTL_TCP.crlf || convert('-----'||CHR(10)||'Отправлено автоматически, не нужно отвечать на это письмо.', 'CL8MSWIN1251')));
      UTL_SMTP.close_data(l_mail_conn);
      UTL_SMTP.quit(l_mail_conn);
  EXCEPTION when OTHERS THEN
      UTL_SMTP.close_connection(l_mail_conn);
      raise_application_error(-20000, SQLERRM);
  END;

  PROCEDURE Email_Notify(pFromMail IN VARCHAR2, 
                         pToMail IN VARCHAR2, 
                         pSubj IN VARCHAR2,
                         pMess IN VARCHAR2,
                         pMailServerHost IN VARCHAR2, 
                         pLogin IN VARCHAR2, 
                         pPasswd IN VARCHAR2)
  IS
  BEGIN
      Send_Mail  (p_to      => pToMail,
                  p_from      => pFromMail,
                  p_message   => pMess,
                  p_subject   => pSubj,
                  p_smtp_host => pMailServerHost,
                  p_login => pLogin,
                  p_passwd => pPasswd);
  END;
  
END nkn_notifi_server;
/
